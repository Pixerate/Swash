//
//  IOSSettingsView.swift
//  Swash
//
//  Settings sheet for iPhone and iPad, grouped like the Mac's tabs (#384): General, Appearance,
//  Writing (the writing aids and the partner's preferences), Account and About. Updates come from
//  the App Store, file associations from the document types, and images aren't copied into a
//  folder on iOS, so only the Mac settings that do something here are shown. The writing partner's
//  mode is chosen from the Writing menu in the toolbar (#379), not here.
//

#if os(iOS)
import SwiftUI
import PixerateStickers
import PixerateStore

struct IOSSettingsView: View {
    @AppStorage("markdownFlavor") private var markdownFlavor: MarkdownFlavor = .github
    @Environment(\.dismiss) private var dismiss
    var access: PixerateAccess = .shared

    private var versionString: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "–"
        let build = info?["CFBundleVersion"] as? String ?? "–"
        return "\(version) (\(build))"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Markdown Flavor", selection: $markdownFlavor) {
                        ForEach(MarkdownFlavor.allCases) { flavor in
                            Text(flavor.displayName).tag(flavor)
                        }
                    }
                } header: {
                    Text("General")
                } footer: {
                    Text("Controls which Markdown syntax extensions are recognised when editing and previewing documents.")
                }
                IOSAppearanceSettingsSections()
                IOSWritingAidsSettingsSection()
                IOSWritingPartnerSettingsSections(access: access)
                PixerateAccountSections(access: access)
                if StickerCatalog.isAvailable {
                    StickerSetsSection()
                }
                Section("About") {
                    LabeledContent("Version", value: versionString)
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .sheetRootNavigation()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .horizontalBarsOnly()
        }
        .task {
            guard !access.isPreview else { return }
            await access.start()
        }
        .onAppear {
            access.clearLastError()
        }
    }
}

extension View {
    /// Keeps a control-heavy sheet's bar horizontal on the iPhone Duo (iOS 27.1). A single text
    /// button ("Done") gains nothing from a vertical bar and would cost the form its width (#65).
    @ViewBuilder
    func horizontalBarsOnly() -> some View {
        #if canImport(SwiftUI, _version: 8.1)
        if #available(iOS 27.1, *) {
            toolbarVerticalBehavior(.disabled)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#Preview("iOS Settings") {
    IOSSettingsView()
}

#Preview("iOS Settings - Dark Mode") {
    IOSSettingsView()
        .preferredColorScheme(.dark)
}
#endif
