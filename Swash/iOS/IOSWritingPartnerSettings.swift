//
//  IOSWritingPartnerSettings.swift
//  Swash
//
//  The writing partner's preferences in Settings › Writing on iPhone and iPad (#109, #229, #384):
//  the Mac's Settings › Writing sections, worded for touch (undo instead of ⌘Z, the edit menu
//  instead of Tab). Each document's mode is chosen from the Writing menu in the toolbar (#379); the
//  switch here is only the mode new documents start with (GOTCHAS #208). While that's off, only the
//  style is shown.
//

#if os(iOS)
import SwiftUI
import PixerateAccount
import PixerateStore

struct IOSWritingPartnerSettingsSections: View {
    @AppStorage(WritingPartnerDefaults.mode) private var mode: WritingPartnerMode = .copyedit
    @AppStorage(WritingPartnerDefaults.ghostwriteStyle) private var ghostwriteStyle: JazzGhostwriteStyle = .general
    @AppStorage("markdownFlavor") private var defaultFlavor: MarkdownFlavor = .github
    @AppStorage(WritingPartnerDefaults.curlyQuotes) private var curlyQuotes = false
    @AppStorage(WritingPartnerDefaults.suggestions) private var suggestions = true
    @AppStorage(WritingPartnerDefaults.announceMarks) private var announceMarks = false
    @State private var proseStats = WritingPartnerStats.load(voice: .punctuate)
    @State private var chatStats = WritingPartnerStats.load(voice: .chat)
    var access: PixerateAccess = .shared
    var previewStoredMode: WritingPartnerMode?
    var previewAvailabilityStatus: OnDeviceBandleaderAvailability.Status? = nil
    var previewDevice: WritingPartnerDevice? = nil
    @Environment(\.scenePhase) private var scenePhase
    private let activeVoice = WritingPartnerActiveVoice.shared

    private var activeStoredMode: WritingPartnerMode { previewStoredMode ?? mode }
    private var availabilityStatus: OnDeviceBandleaderAvailability.Status {
        previewAvailabilityStatus ?? AppleIntelligenceMonitor.shared.status
    }
    private var device: WritingPartnerDevice {
        previewDevice ?? .currentOnMainActor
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
    private var hasLapsedGhostwrite: Bool { activeStoredMode.hasLapsedGhostwrite(isSubscribed: access.isSubscribed) }

    private var provider: WritingPartnerProvider { WritingPartnerDefaults.provider() }
    private var languageReason: String? { activeVoice.unsupportedLanguageReason(for: provider) }
    private var flavor: MarkdownFlavor { activeVoice.currentFlavor(default: defaultFlavor) }
    private var voice: WritingPartnerVoice { WritingPartnerVoice(flavor: flavor) }
    private var stats: WritingPartnerStats { voice == .chat ? chatStats : proseStats }

    private var learnedRules: [PunctuationRule] {
        PunctuationRule.allCases.filter { $0 != .spelling && ($0 != .curlyQuotes || curlyQuotes) && voice.rules.contains($0) && stats.hasUsed($0) }
    }

    /// Why the partner is off, or how to turn it on: the mode is chosen in the Writing menu.
    private var offNote: String {
        var lines: [String] = []
        if hasLapsedGhostwrite {
            lines.append("Ghostwrite comes back with Swash Pro.")
        }
        if activeStoredMode.isOn {
            lines.append(WritingPartnerMode.copyeditUnavailableReason(status: availabilityStatus, device: device))
        } else {
            lines.append("New documents start with the writing partner off. Turn it on in a document from the Writing menu while writing; its other settings show here once it’s on for new documents.")
        }
        return lines.joined(separator: "\n\n")
    }

    var body: some View {
        Section {
            WritingPartnerDefaultModePicker(mode: Binding(get: { activeStoredMode }, set: { mode = $0 }))
            if access.isSubscribed || effectiveMode == .ghostwrite {
                WritingPartnerGhostwriteStylePicker(style: $ghostwriteStyle)
                    .disabled(effectiveMode == .off)
            }
        }
        if effectiveMode.isOn {
            onSections
        } else {
            if activeStoredMode.isOn && availabilityStatus != .available {
                Section {
                    appleIntelligenceStatusRow
                }
            }
            // Nothing else applies while the partner is off; the style still plays (#314)
            IOSWritingPartnerStyleSection(level: .copyedit, header: "Writing Partner", note: offNote)
        }
    }

    @ViewBuilder private var appleIntelligenceStatusRow: some View {
        LabeledContent {
            if availabilityStatus == .modelNotReady {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Getting ready")
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(OnDeviceBandleaderAvailability.statusMessage(for: availabilityStatus, device: device))
                    .foregroundStyle(.secondary)
            }
        } label: {
            Text("Apple Intelligence")
            Text(OnDeviceBandleaderAvailability.statusDetail(
                for: availabilityStatus,
                isSubscribed: access.isSubscribed,
                device: device
            ))
        }
    }

    @ViewBuilder private var onSections: some View {
        Section {
            Toggle(isOn: $suggestions.animation()) {
                Text("Suggestions")
                Text("Underlines fixes it isn't sure of instead of making them.")
            }
            // Only a choice while Suggestions is on
            if suggestions {
                Toggle("Announce suggestions with VoiceOver", isOn: $announceMarks)
            }
        } header: {
            Text("Writing Partner")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if hasLapsedGhostwrite {
                    Text("Ghostwrite comes back with Swash Pro.")
                }
                Text("\(effectiveMode.summary) Each fix is its own undo step. Writing Partner Edits in the Writing menu shows what it changed, to revert one edit or a whole layer.")
                if let voiceNote = WritingPartnerVoice.settingsNote(for: flavor) {
                    Text(voiceNote)
                }
            }
        }

        // The style alone: the same sample whatever the mode, so it plays with the partner Off (#314)
        IOSWritingPartnerStyleSection(level: .copyedit)

        Section {
            if availabilityStatus != .available {
                appleIntelligenceStatusRow
            }
            if let languageReason {
                LabeledContent("Language", value: languageReason)
            }
        } footer: {
            if access.isSubscribed {
                Text(WritingPartnerPrivacy.footer(
                    OnDeviceBandleaderAvailability.settingsFooter(
                        status: availabilityStatus,
                        isSubscribed: true,
                        device: device
                    )
                ))
            } else {
                Text(WritingPartnerPrivacy.footer(
                    OnDeviceBandleaderAvailability.settingsFooter(
                        status: availabilityStatus,
                        isSubscribed: false,
                        device: device
                    ),
                    link: "What the writing partner sends"
                ))
            }
        }

        Section {
            Toggle("Curly quotes", isOn: $curlyQuotes)
        } header: {
            Text("Typography")
        } footer: {
            Text("Turns straight quotes into curly ones in prose. Dashes (--, ---) and ellipses (...) are converted too; undoing a fix teaches the partner to do it less.")
        }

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
            // Only while there's something to forget
            if !stats.rules.isEmpty {
                Button("Reset What It Has Learned", role: .destructive) {
                    UserDefaults.standard.removeObject(forKey: WritingPartnerDefaults.statsKey(for: voice))
                    reloadStats()
                }
            }
        } header: {
            Text("What It Has Learned")
        } footer: {
            Text("Spelling, grammar and formatting are all on. Undoing or reverting a fix makes it less likely; two in a row stop it.")
        }
        .onAppear {
            reloadStats()
            if previewAvailabilityStatus == nil && !access.isPreview {
                AppleIntelligenceMonitor.shared.refresh()
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active && previewAvailabilityStatus == nil && !access.isPreview {
                AppleIntelligenceMonitor.shared.refresh()
            }
        }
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
    Form {
        IOSWritingPartnerSettingsSections(
            access: .preview(distribution: .appStore),
            previewAvailabilityStatus: .available,
            previewDevice: .iPhone
        )
    }
}

#Preview("Writing Partner (Apple Intelligence Off - iPhone)") {
    Form {
        IOSWritingPartnerSettingsSections(
            access: .preview(distribution: .appStore),
            previewAvailabilityStatus: .appleIntelligenceNotEnabled,
            previewDevice: .iPhone
        )
    }
}

#Preview("Writing Partner (Apple Intelligence Preparing - iPhone)") {
    Form {
        IOSWritingPartnerSettingsSections(
            access: .preview(distribution: .appStore),
            previewAvailabilityStatus: .modelNotReady,
            previewDevice: .iPhone
        )
    }
}

#Preview("Writing Partner (Apple Intelligence Not Supported - iPad)") {
    Form {
        IOSWritingPartnerSettingsSections(
            access: .preview(distribution: .appStore),
            previewAvailabilityStatus: .deviceNotEligible,
            previewDevice: .iPad
        )
    }
}

#Preview("Writing Partner (Off)") {
    Form {
        IOSWritingPartnerSettingsSections(
            access: .preview(distribution: .appStore),
            previewStoredMode: .off,
            previewAvailabilityStatus: .available,
            previewDevice: .iPhone
        )
    }
}

#Preview("Writing Partner (Lapsed Ghostwrite)") {
    Form {
        IOSWritingPartnerSettingsSections(
            access: .preview(distribution: .appStore),
            previewStoredMode: .ghostwrite,
            previewAvailabilityStatus: .available,
            previewDevice: .iPhone
        )
    }
}

#Preview("Writing Partner (Swash Pro, Apple Intelligence Ready)") {
    Form {
        IOSWritingPartnerSettingsSections(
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
            previewAvailabilityStatus: .available,
            previewDevice: .iPhone
        )
    }
}

#Preview("Writing Partner (Swash Pro, No Apple Intelligence - iPad)") {
    Form {
        IOSWritingPartnerSettingsSections(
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
            previewAvailabilityStatus: .deviceNotEligible,
            previewDevice: .iPad
        )
    }
}

#Preview("Writing Partner - Dark Mode") {
    Form {
        IOSWritingPartnerSettingsSections(
            access: .preview(distribution: .appStore),
            previewAvailabilityStatus: .appleIntelligenceNotEnabled,
            previewDevice: .iPhone
        )
    }
    .preferredColorScheme(.dark)
}
#endif
