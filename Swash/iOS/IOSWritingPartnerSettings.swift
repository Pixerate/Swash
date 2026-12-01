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
        PunctuationRule.allCases.filter { $0 != .spelling && ($0 != .curlyQuotes || curlyQuotes) && voice.rules.contains($0) && stats.hasUsed($0) }
    }

    private var pauseTier: String {
        if access.isSubscribed, let until = access.pausedUntil, until > .now {
            return "Paused until \(until.formatted(date: .omitted, time: .shortened))"
        }
        return WritingPartnerProvider.pauseSummary(isSubscribed: access.isSubscribed, provider: provider, device: "this device")
    }

    // The same five sections as the Mac's Settings › Writing (#229)
    var body: some View {
        Form {
            Section {
                Toggle(isOn: $suggestions) {
                    Text("Suggestions")
                    Text("Underlines fixes it isn't sure of instead of making them.")
                }
                .disabled(effectiveMode == .off)
                Toggle("Announce suggestions with VoiceOver", isOn: $announceMarks)
                    .disabled(effectiveMode == .off || !suggestions)
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    if hasLapsedGhostwrite {
                        Text("Ghostwrite comes back with Swash Pro.")
                    }
                    Text(effectiveMode.isOn ? "\(effectiveMode.summary) Each fix is its own undo step. Writing Partner Edits in the Writing menu shows what it changed, to revert one edit or a whole layer." : "The writing partner is off. Turn it on from the Writing menu while writing.")
                    if let voiceNote = WritingPartnerVoice.settingsNote(for: flavor) {
                        Text(voiceNote)
                    }
                }
            }

            // The style alone: the same sample whatever the mode, so it plays with the partner Off (#314)
            IOSWritingPartnerStyleSection(level: .copyedit)

            Section {
                LabeledContent("When you pause", value: pauseTier)
                if let languageReason {
                    LabeledContent("Language", value: languageReason)
                }
            } footer: {
                if access.isSubscribed {
                    Text(WritingPartnerPrivacy.footer("Sends the paragraph you just wrote to Pixerate when you pause: for corrections in Copyedit, and to rewrite it in Ghostwrite. Code, math and tables are never sent. Without a connection, the partner carries on with what this device can do."))
                } else {
                    Text(WritingPartnerPrivacy.footer("Copyedit works on this device without Swash Pro. Ghostwrite requires Swash Pro.", link: "What the writing partner sends"))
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
                if learnedRules.isEmpty {
                    Text("Nothing yet. Rules appear here once the partner has used them.")
                        .foregroundStyle(.secondary)
                }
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
        }
        .navigationTitle("Writing Partner")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            guard !access.isPreview else { return }
            await access.start()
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
