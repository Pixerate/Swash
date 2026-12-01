//
//  IOSWritingPartnerSettings.swift
//  Swash
//
//  Settings › Writing Partner on iPhone and iPad (#109, #229): the same five sections as the Mac's
//  Settings › Writing, worded for touch (undo instead of ⌘Z, the edit menu instead of Tab).
//

#if os(iOS)
import SwiftUI
import PixerateAccount
import PixerateStore

struct IOSWritingPartnerSettings: View {
    @AppStorage(WritingPartnerDefaults.mode) private var mode: WritingPartnerMode = .copyedit
    @AppStorage("markdownFlavor") private var defaultFlavor: MarkdownFlavor = .github
    @AppStorage(WritingPartnerDefaults.curlyQuotes) private var curlyQuotes = false
    @AppStorage(WritingPartnerDefaults.suggestions) private var suggestions = true
    @AppStorage(WritingPartnerDefaults.announceMarks) private var announceMarks = false
    @State private var proseStats = WritingPartnerStats.load(voice: .punctuate)
    @State private var chatStats = WritingPartnerStats.load(voice: .chat)
    @State private var showProPaywall = false
    var access: PixerateAccess = .shared
    var previewStoredMode: WritingPartnerMode?
    private let activeVoice = WritingPartnerActiveVoice.shared

    private var activeStoredMode: WritingPartnerMode { previewStoredMode ?? mode }
    private var effectiveMode: WritingPartnerMode { activeStoredMode.effective(isSubscribed: access.isSubscribed) }
    private var hasLapsedGhostwrite: Bool { activeStoredMode.hasLapsedGhostwrite(isSubscribed: access.isSubscribed) }

    private var provider: WritingPartnerProvider { WritingPartnerDefaults.provider() }
    private var languageReason: String? { activeVoice.unsupportedLanguageReason(for: provider) }
    private var flavor: MarkdownFlavor { activeVoice.currentFlavor(default: defaultFlavor) }
    private var voice: WritingPartnerVoice { WritingPartnerVoice(flavor: flavor) }
    private var stats: WritingPartnerStats { voice == .chat ? chatStats : proseStats }

    private var learnedRules: [PunctuationRule] {
        PunctuationRule.allCases.filter { $0 != .spelling && ($0 != .curlyQuotes || curlyQuotes) && voice.rules.contains($0) }
    }

    private var pauseTier: String {
        if access.isSubscribed {
            if let until = access.pausedUntil, until > .now { return "Paused until \(until.formatted(date: .omitted, time: .shortened))" }
            return "Pixerate, or on this device when offline"
        }
        return provider == .onDevice ? "On this device (Apple Intelligence)" : "Basic fixes only"
    }

    // The same five sections as the Mac's Settings › Writing (#229)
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
                    IOSWritingPartnerModePicker(
                        selection: Binding(
                            get: { effectiveMode },
                            set: { mode = $0 }
                        ),
                        onRequirePro: { showProPaywall = true }
                    )
                }
                Toggle(isOn: $suggestions) {
                    Text("Suggestions")
                    Text("Underlines fixes it isn't sure of instead of making them.")
                }
                .disabled(effectiveMode == .off)
                Toggle("Announce suggestions with VoiceOver", isOn: $announceMarks)
                    .disabled(effectiveMode == .off || !suggestions)
                LabeledContent("Voice", value: WritingPartnerVoice.summary(for: flavor))
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if hasLapsedGhostwrite {
                        Text("Ghostwrite comes back with Swash Pro.")
                    }
                    Text(effectiveMode.isOn ? "\(effectiveMode.summary) Each fix is its own undo step. Writing Partner Edits in the editor's menu shows what it changed, to revert one edit or a whole layer." : effectiveMode.summary)
                }
            }

            IOSWritingPartnerStyleSection(level: effectiveMode)

            Section {
                LabeledContent("When you pause", value: pauseTier)
                if let languageReason {
                    LabeledContent("Language", value: languageReason)
                }
            } footer: {
                if access.isSubscribed {
                    Text("Sends the paragraph you just wrote to Pixerate when you pause: for corrections in Copyedit, and to rewrite it in Ghostwrite. Code, math and tables are never sent. Without a connection, the partner carries on with what this device can do.")
                } else {
                    Text("Copyedit works on this device without Swash Pro. Ghostwrite requires Swash Pro.")
                }
            }
            .disabled(effectiveMode == .off)

            Section {
                Toggle("Curly quotes", isOn: $curlyQuotes)
            } header: {
                Text("Typography")
            }
            .disabled(effectiveMode == .off)

            Section {
                ForEach(learnedRules, id: \.self) { rule in
                    LabeledContent {
                        if !WritingPartnerDefaults.isRuleEnabled(rule) {
                            Text("Off").foregroundStyle(.tertiary)
                        } else if stats.isActive(rule) {
                            Text("On").foregroundStyle(.secondary)
                        } else {
                            Text("Stopped after you undid it").foregroundStyle(.orange)
                        }
                    } label: {
                        Text(rule.title)
                        if let example = rule.example {
                            Text(example)
                        }
                    }
                }
                Button("Reset What It Has Learned", role: .destructive) {
                    UserDefaults.standard.removeObject(forKey: WritingPartnerDefaults.statsKey(for: voice))
                    reloadStats()
                }
                .disabled(stats.rules.isEmpty)
            } header: {
                Text("What It Has Learned")
            } footer: {
                Text("Spelling, grammar and formatting are all on. Undoing or reverting a fix makes it less likely; two in a row stop it.")
            }
            .disabled(effectiveMode == .off)

            Section {
                Link("What the writing partner sends",
                     destination: URL(string: "https://github.com/Pixerate/Swash/blob/main/docs/writing-partner-privacy.md")!)
            }
        }
        .navigationTitle("Writing Partner")
        .navigationBarTitleDisplayMode(.inline)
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

    private func reloadStats() {
        proseStats = WritingPartnerStats.load(voice: .punctuate)
        chatStats = WritingPartnerStats.load(voice: .chat)
    }
}

/// Native `UISegmentedControl` with Ghostwrite disabled and overlaid by a Swash Pro tap target
/// when Pro is not active (#268).
private struct IOSWritingPartnerModePicker: View {
    @Binding var selection: WritingPartnerMode
    var onRequirePro: () -> Void

    var body: some View {
        ZStack {
            LockedSegmentedControl(selection: $selection)
            HStack(spacing: 0) {
                Color.clear
                    .allowsHitTesting(false)
                    .frame(maxWidth: .infinity)
                Color.clear
                    .allowsHitTesting(false)
                    .frame(maxWidth: .infinity)
                Button(action: onRequirePro) {
                    HStack(spacing: 3) {
                        Spacer(minLength: 0)
                        Image(systemName: "lock.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.trailing, 8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Ghostwrite, Swash Pro")
                .accessibilityHint("Opens Swash Pro")
            }
        }
        .frame(height: 32)
    }
}

private struct LockedSegmentedControl: UIViewRepresentable {
    @Binding var selection: WritingPartnerMode

    func makeCoordinator() -> Coordinator {
        Coordinator(selection: $selection)
    }

    func makeUIView(context: Context) -> UISegmentedControl {
        let control = UISegmentedControl(items: [
            WritingPartnerMode.off.title,
            WritingPartnerMode.copyedit.title,
            WritingPartnerMode.ghostwrite.title
        ])
        control.setEnabled(false, forSegmentAt: 2)
        control.selectedSegmentIndex = segmentIndex(for: selection)
        control.addTarget(context.coordinator, action: #selector(Coordinator.valueChanged(_:)), for: .valueChanged)
        return control
    }

    func updateUIView(_ uiView: UISegmentedControl, context: Context) {
        let target = segmentIndex(for: selection)
        if uiView.selectedSegmentIndex != target {
            uiView.selectedSegmentIndex = target
        }
    }

    private func segmentIndex(for mode: WritingPartnerMode) -> Int {
        switch mode {
        case .off: return 0
        case .copyedit: return 1
        case .ghostwrite: return 1
        }
    }

    final class Coordinator: NSObject {
        var selection: Binding<WritingPartnerMode>

        init(selection: Binding<WritingPartnerMode>) {
            self.selection = selection
        }

        @objc func valueChanged(_ sender: UISegmentedControl) {
            switch sender.selectedSegmentIndex {
            case 0: selection.wrappedValue = .off
            case 1: selection.wrappedValue = .copyedit
            default: sender.selectedSegmentIndex = segmentIndexFallback()
            }
        }

        private func segmentIndexFallback() -> Int {
            selection.wrappedValue == .off ? 0 : 1
        }
    }
}

#Preview("Writing Partner (Free)") {
    NavigationStack {
        IOSWritingPartnerSettings(access: .preview(distribution: .appStore))
    }
}

#Preview("Writing Partner (Lapsed Ghostwrite)") {
    NavigationStack {
        IOSWritingPartnerSettings(
            access: .preview(distribution: .appStore),
            previewStoredMode: .ghostwrite
        )
    }
}

#Preview("Writing Partner (Swash Pro)") {
    NavigationStack {
        IOSWritingPartnerSettings(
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
}

#Preview("Writing Partner - Dark Mode") {
    NavigationStack {
        IOSWritingPartnerSettings(access: .preview(distribution: .appStore))
    }
    .preferredColorScheme(.dark)
}
#endif
