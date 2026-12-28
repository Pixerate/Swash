//
//  IOSWritingPartnerModePicker.swift
//  Swash
//
//  The toolbar's writing partner switch on iPhone and iPad (#379): a sheet with a card for each
//  mode, its sample playing in the chosen partner style, so you can see what a mode does before
//  choosing it. A sheet on iPhone and a form sheet on iPad, rather than a popover, because the
//  switch can be in the toolbar's overflow menu (GOTCHAS #55).
//

#if os(iOS)
import SwiftUI

struct IOSWritingPartnerModePicker: View {
    var proBridge: WritingPartnerProBridge = .shared
    var previewMode: WritingPartnerMode? = nil
    /// The document the picker chooses for (GOTCHAS #208): the choice changes it alone.
    var document: DocumentActivityModel? = nil
    var isPaused: Binding<Bool>
    /// The default, for a document that hasn't chosen a mode of its own.
    @AppStorage(WritingPartnerDefaults.mode) private var defaultMode: WritingPartnerMode = .copyedit
    var onShowEdits: () -> Void
    var onDone: () -> Void
    private var storedMode: WritingPartnerMode { document?.storedPartnerMode(default: defaultMode) ?? defaultMode }
    @AppStorage(WritingPartnerDefaults.style) private var style = WritingPartnerDefaults.defaultStyle
    @State private var showingPaywall = false

    private var activeStoredMode: WritingPartnerMode { previewMode ?? storedMode }
    private var effectiveMode: WritingPartnerMode { proBridge.effectiveMode(for: activeStoredMode) }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(WritingPartnerMode.allCases) { mode in
                        Button {
                            choose(mode)
                        } label: {
                            IOSWritingPartnerModeRow(mode: mode, style: style,
                                                     isSelected: effectiveMode == mode,
                                                     needsPro: proBridge.needsPro(mode),
                                                     note: note(for: mode))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(effectiveMode == mode ? .isSelected : [])
                    }
                } footer: {
                    Text("Every fix is its own undo. Undo one and the partner learns to make it less often.")
                }
                // Pausing only means something while the partner is on
                if effectiveMode != .off {
                    Section {
                        Toggle("Pause for This Document", isOn: isPaused)
                    }
                }
                Section {
                    Button("Writing Partner Edits") {
                        onShowEdits()
                    }
                }
            }
            .navigationTitle("Writing Partner")
            .navigationBarTitleDisplayMode(.inline)
            .sheetRootNavigation()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", action: onDone)
                }
            }
            .horizontalBarsOnly()
        }
        .sheet(isPresented: $showingPaywall) {
            if let makeSheet = proBridge.makePaywallSheet {
                makeSheet()
            }
        }
    }

    /// Why a mode can't run as chosen, or what choosing it shares.
    private func note(for mode: WritingPartnerMode) -> AttributedString? {
        switch mode {
        case .off:
            return nil
        case .copyedit:
            let status = AppleIntelligenceMonitor.shared.status
            return proBridge.canCopyedit
                ? nil
                : AttributedString(WritingPartnerMode.copyeditUnavailableReason(status: status, device: .currentOnMainActor))
        case .ghostwrite:
            if activeStoredMode == .ghostwrite && !proBridge.isSubscribed && proBridge.hasLoadedEntitlements {
                return AttributedString("Ghostwrite comes back with Swash Pro.")
            }
            return WritingPartnerPrivacy.footer("When you pause, the paragraph you just wrote goes to Pixerate to be rewritten. Code, math and tables are never sent.")
        }
    }

    /// Applies `mode` and closes, or opens Swash Pro over the cards when the mode needs it (#268).
    private func choose(_ mode: WritingPartnerMode) {
        guard !proBridge.needsPro(mode) else {
            showingPaywall = true
            return
        }
        // The cards already show what each mode does, so the first-use introduction (#314) isn't needed
        WritingPartnerDefaults.markIntroduced(mode)
        if previewMode == nil {
            proBridge.selectMode(mode, for: document, onPaywall: { showingPaywall = true })
        }
        onDone()
    }
}

/// One mode's card: its symbol, name and what it does, its sample, and whether it's chosen.
struct IOSWritingPartnerModeRow: View {
    let mode: WritingPartnerMode
    let style: String
    var isSelected = false
    var needsPro = false
    var note: AttributedString? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Label(mode.title, image: mode.symbolName)
                    .font(.headline)
                if needsPro {
                    Text("Swash Pro")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tint)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(.tint.opacity(0.12), in: Capsule())
                }
                Spacer(minLength: 8)
                if isSelected {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
            }
            Text(mode.summary)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            IOSWritingPartnerStylePreview(style: style, level: mode)
                .frame(height: 56)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .accessibilityElement()
                .accessibilityLabel(WritingPartnerPreviewScript.script(for: mode).accessibilityLabel)
            if let note {
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}

#Preview("Mode picker - Copyedit (Free)") {
    @Previewable @State var paused = false
    IOSWritingPartnerModePicker(proBridge: .preview(isSubscribed: false), previewMode: .copyedit,
                                isPaused: $paused, onShowEdits: {}, onDone: {})
}

#Preview("Mode picker - Ghostwrite (Pro)") {
    @Previewable @State var paused = true
    IOSWritingPartnerModePicker(proBridge: .preview(isSubscribed: true), previewMode: .ghostwrite,
                                isPaused: $paused, onShowEdits: {}, onDone: {})
}

#Preview("Mode picker - Off") {
    @Previewable @State var paused = false
    IOSWritingPartnerModePicker(proBridge: .preview(isSubscribed: false), previewMode: .off,
                                isPaused: $paused, onShowEdits: {}, onDone: {})
}

#Preview("Mode row - Ghostwrite, needs Pro", traits: .sizeThatFitsLayout) {
    IOSWritingPartnerModeRow(mode: .ghostwrite, style: WritingPartnerDefaults.defaultStyle, needsPro: true)
        .padding()
}
#endif
