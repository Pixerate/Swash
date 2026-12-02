//
//  WritingPartnerStyleSettings.swift
//  Swash
//
//  Settings › Writing: how the writing partner's fixes look (#100). The styles are Flair's text
//  treatments, and the preview plays the chosen one on a sample sentence. In Settings it always
//  plays Copyedit's misspelt word, so a style can be seen and chosen with the partner Off (#314);
//  the mode introduction plays each mode's own sample (rough notes rewritten for Ghostwrite).
//

#if os(macOS)
import AppKit
import FlairEffects
import SwiftUI

/// The "Partner style" picker and its preview of `level` (Copyedit's sample, whatever the mode).
struct WritingPartnerStyleSection: View {
    var level: WritingPartnerMode = .copyedit
    @AppStorage(WritingPartnerDefaults.style) private var style = WritingPartnerDefaults.defaultStyle

    /// Every treatment, the partner's default first.
    private var styles: [FlairTextTreatment] {
        FlairTextTreatments.all.sorted { a, b in
            (a.id == WritingPartnerDefaults.defaultStyle ? 0 : 1) < (b.id == WritingPartnerDefaults.defaultStyle ? 0 : 1)
        }
    }

    var body: some View {
        Section {
            Picker("Partner style", selection: $style) {
                ForEach(styles, id: \.id) { treatment in
                    Text(treatment.name).tag(treatment.id)
                }
            }
            WritingPartnerStylePreview(style: style, level: level)
                .frame(height: 64)
                .accessibilityLabel(WritingPartnerPreviewScript.script(for: level).accessibilityLabel)
        }
    }
}

struct WritingPartnerStylePreview: NSViewRepresentable {
    let style: String
    let level: WritingPartnerMode

    func makeNSView(context: Context) -> WritingPartnerStylePreviewView { WritingPartnerStylePreviewView() }

    func updateNSView(_ view: WritingPartnerStylePreviewView, context: Context) {
        view.style = style
        view.level = level
    }
}

/// A writing partner mode's name, what it does and its sample played in the chosen style: the
/// toolbar switch's tooltip, and the top of the mode's introduction.
struct WritingPartnerModeCard: View {
    let mode: WritingPartnerMode
    var isPaused = false
    /// Why the partner can't do more here, such as Copyedit needing Apple Intelligence or Swash Pro.
    var note: String? = nil
    @AppStorage(WritingPartnerDefaults.style) private var style = WritingPartnerDefaults.defaultStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(mode.title, image: isPaused ? WritingPartnerMode.pausedSymbolName : mode.symbolName)
                .font(.headline)
            Text(isPaused ? "Paused for this document. \(mode.summary)" : mode.summary)
                .fixedSize(horizontal: false, vertical: true)
            if let note {
                Text(note)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            WritingPartnerStylePreview(style: style, level: mode)
                .frame(height: 64)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityLabel(WritingPartnerPreviewScript.script(for: mode).accessibilityLabel)
        }
    }
}

/// What a writing partner mode does, the first time someone chooses it from the toolbar or the
/// Edit menu (#314): a popover on the toolbar's mode switch, shown once per mode, that doesn't
/// stop the writing.
struct WritingPartnerModeIntroduction: View {
    let mode: WritingPartnerMode
    var onDone: () -> Void = {}
    @AppStorage(WritingPartnerDefaults.style) private var style = WritingPartnerDefaults.defaultStyle
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            WritingPartnerModeCard(mode: mode)
            Text("Every fix is its own undo. Undo one with ⌘Z and the partner learns to make it less often.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if mode == .ghostwrite {
                Text(WritingPartnerPrivacy.footer("When you pause, the paragraph you just wrote goes to Pixerate to be rewritten. Code, math and tables are never sent."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button("Writing Settings…") {
                    UserDefaults.standard.set("writing", forKey: WritingPartnerDefaults.settingsTabKey)
                    openSettings()
                    onDone()
                }
                Spacer()
                Button("Got It", action: onDone)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 320)
    }
}

#Preview("Mode card - Ghostwrite") {
    WritingPartnerModeCard(mode: .ghostwrite)
        .padding(14)
        .frame(width: 300)
}

#Preview("Mode card - Off, no Apple Intelligence") {
    WritingPartnerModeCard(mode: .off, note: WritingPartnerMode.copyeditUnavailableReason)
        .padding(14)
        .frame(width: 300)
}

#Preview("Mode card - Copyedit, paused") {
    WritingPartnerModeCard(mode: .copyedit, isPaused: true)
        .padding(14)
        .frame(width: 300)
}

#Preview("Mode introduction - Copyedit") {
    WritingPartnerModeIntroduction(mode: .copyedit)
}

#Preview("Mode introduction - Ghostwrite") {
    WritingPartnerModeIntroduction(mode: .ghostwrite)
}

#Preview("Partner style") {
    @Previewable @State var level = WritingPartnerMode.copyedit
    Form {
        Picker("Level", selection: $level) {
            ForEach(WritingPartnerMode.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
        WritingPartnerStyleSection(level: level)
    }
    .formStyle(.grouped)
    .frame(width: 480)
}

#Preview("First-run introduction (#112)") {
    let view = PartnerIntroductionView(frame: NSRect(origin: .zero, size: PartnerIntroductionView.preferredSize))
    view.configure(onChooseMode: { _ in }, onDismiss: {})
    return view
}

#Preview("First-undo reminder (#112)") {
    let view = PartnerUndoReminderView(frame: NSRect(origin: .zero, size: PartnerUndoReminderView.preferredSize))
    view.configure(onPause: {}, onDismiss: {})
    return view
}

// MARK: - Previews

#Preview("Writing Partner Style Section - Ghostwrite", traits: .sectionContainer) {
    WritingPartnerStyleSection(level: .ghostwrite)
}

#Preview("Writing Partner Style Section - Off", traits: .sectionContainer) {
    WritingPartnerStyleSection(level: .off)
}
#endif
