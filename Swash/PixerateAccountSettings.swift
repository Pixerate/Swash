//
//  PixerateAccountSettings.swift
//  Swash
//
//  The Account settings shared by the Mac's Account tab and the iOS Settings sheet (#60, #149),
//  in two parts kept apart: Swash's own (Swash Pro and the writing partner's privacy), then the
//  optional Pixerate account, which shows only what pixerate.com/settings/account shows too
//  (who is signed in, the team, the Support ID) and opens that page, signed in, for the rest.
//

import SwiftUI
import PixerateAccount
import PixerateStore

struct PixerateAccountSections: View {
    static let directDistributionMessage = "Sign in to use Pixerate Pro."

    var access: PixerateAccess = .shared
    var store: PixerateStore?
    /// Preview override for displaying the signed-in state without a live token exchange.
    var previewSignedInUser: AuthUser?
    var previewSignedInTeams: [Team] = []

    @Environment(\.openURL) private var openURL
    @State private var showMovePurchaseAlert = false
    @State private var linkError: String?
    /// The website path being opened, while its sign-in link is fetched.
    @State private var openingPath: String?

    private var activeStore: PixerateStore { store ?? access.store }
    private var account: PixerateAccountClient { access.account }
    private var isSignedIn: Bool { account.isAuthenticated || previewSignedInUser != nil }
    private var displayedUser: AuthUser? { account.user ?? previewSignedInUser }
    private var displayedTeams: [Team] { account.teams.isEmpty ? previewSignedInTeams : account.teams }

    var body: some View {
        Group {
            // Swash's own
            swashProSection
            privacySection
            // The Pixerate account, the same as on pixerate.com
            pixerateAccountSection
        }
        .onAppear {
            activeStore.lastError = nil
            linkError = nil
        }
        .onChange(of: activeStore.lastError) { _, newError in
            if newError?.isCancellation == true {
                activeStore.lastError = nil
            }
        }
    }

    // MARK: - Swash Pro Section

    @ViewBuilder private var swashProSection: some View {
        Section {
            if let source = activeStore.proSource {
                LabeledContent("Status") {
                    Text(source.statusText(appProName: "Swash Pro"))
                        .foregroundStyle(Color.accentColor)
                }
                if source == .complimentary,
                   let expiresAt = activeStore.complimentaryExpiresAt ?? account.activeTeam?.complimentary?.expiresAtDate {
                    Text("Pixerate has given you Pro until \(expiresAt, style: .date).")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                if source.isManagedInAppStore {
                    Button("Manage Subscription…") {
                        activeStore.openManageSubscriptions { openURL($0) }
                    }
                } else if Self.isManagedOnWebsite(source) {
                    // Bought on pixerate.com: its account page opens Stripe's portal to change
                    // plan, update the card or cancel
                    webPageButton("Manage Subscription…", path: PixerateAccess.accountPagePath)
                }
                if activeStore.canPurchase {
                    Button("Restore Purchases") {
                        Task { await activeStore.restore() }
                    }
                    .disabled(activeStore.isPurchasing)
                }
                if let error = displayedStoreError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            } else if activeStore.distribution == .appStore {
                PixerateProPaywall(
                    store: activeStore,
                    title: "Swash Pro",
                    features: proFeatures,
                    termsURL: PixerateAccess.termsURL,
                    privacyURL: PixerateAccess.privacyURL,
                    directMessage: Self.directDistributionMessage
                )
            } else {
                GetSwashProButton(access: access)
                Text(Self.directDistributionMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if let error = displayedStoreError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }
            if let until = access.pausedUntil, until > .now {
                Text("Pixerate asked Swash to wait. The writing partner resumes \(until, style: .relative).")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Swash Pro")
        }
    }

    // MARK: - Pixerate Account Section

    @ViewBuilder private var pixerateAccountSection: some View {
        Section {
            if isSignedIn {
                signedIn
            } else {
                signedOut
            }
            if activeStore.supportId != nil {
                PixerateSupportIDRow(supportId: activeStore.supportId)
            }
            // Swash's part of the support page, with this Support ID on its email form
            Button("Swash Support…") {
                openURL(PixerateAccess.supportURL(supportId: activeStore.supportId))
            }
            if isSignedIn {
                accountButtons
            }
            if let error = displayedAccountError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
            }
        } header: {
            Text("Pixerate Account")
        } footer: {
            Text(Self.accountFooter(signedIn: isSignedIn))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .alert(
            "This App Store purchase is linked to another Pixerate account. Move it to this account?",
            isPresented: $showMovePurchaseAlert
        ) {
            Button("Move to This Account") {
                Task { await confirmMoveLink() }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder private var signedOut: some View {
        if account.isAuthenticating {
            HStack {
                ProgressView().controlSize(.small)
                Text("Waiting for Pixerate…")
                Spacer()
                Button("Cancel") { account.cancelSignIn() }
            }
        } else {
            HStack {
                Text("Not signed in")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Sign In with Pixerate…") {
                    Task { await signInAndLink() }
                }
            }
        }
    }

    @ViewBuilder private var signedIn: some View {
        LabeledContent("Signed in as") {
            Text(displayedUser?.displayName ?? displayedUser?.email ?? "Pixerate account")
                .textSelection(.enabled)
        }
        if displayedTeams.count > 1 {
            Picker("Team", selection: Binding(
                get: { account.activeTeam?.id ?? displayedTeams.first?.id ?? "" },
                set: { access.selectTeam($0) }
            )) {
                ForEach(displayedTeams) { team in
                    Text(team.name).tag(team.id)
                }
            }
        } else if let team = account.activeTeam ?? displayedTeams.first {
            LabeledContent("Team", value: team.name)
        }
    }

    /// Manage and delete open pixerate.com signed in; deleting still asks the person to sign in
    /// again there.
    /// One row per button on iOS, where a form row is narrow; one row of buttons on macOS.
    @ViewBuilder private var accountButtons: some View {
        #if os(iOS)
        webPageButton("Manage Account", path: PixerateAccess.accountPagePath)
        webPageButton("Delete Account…", path: PixerateAccess.deleteAccountPagePath)
        signOutButton
        #else
        HStack {
            webPageButton("Manage Account", path: PixerateAccess.accountPagePath)
            webPageButton("Delete Account…", path: PixerateAccess.deleteAccountPagePath)
            Spacer()
            signOutButton
        }
        #endif
    }

    /// Opens a page of pixerate.com signed in, with a spinner while the link is fetched.
    private func webPageButton(_ title: String, path: String) -> some View {
        Button {
            openWebPage(path)
        } label: {
            HStack {
                Text(title)
                if openingPath == path {
                    Spacer()
                    ProgressView().controlSize(.small)
                }
            }
        }
        .disabled(openingPath != nil)
    }

    private var signOutButton: some View {
        Button("Sign Out", role: .destructive) {
            linkError = nil
            access.signOut()
        }
        .disabled(openingPath != nil)
    }

    private func openWebPage(_ path: String) {
        openingPath = path
        Task {
            let url = await access.webPageURL(path: path)
            openingPath = nil
            openURL(url)
        }
    }

    /// Whether Pro from `source` is a subscription bought on pixerate.com, managed on its account
    /// page: Swash Pro or Pixerate Pro from a plan, not the App Store, a gift or offline.
    static func isManagedOnWebsite(_ source: PixerateProSource) -> Bool {
        switch source {
        case .plan, .pixeratePro: true
        case .appStore, .complimentary, .offline: false
        }
    }

    static func accountFooter(signedIn: Bool) -> String {
        signedIn
            ? "Your account, its teams and subscriptions are on pixerate.com. Deleting the account doesn't cancel App Store subscriptions."
            : "Optional: sign in or create a free Pixerate account to collaborate and to manage your account on pixerate.com."
    }

    private func signInAndLink() async {
        linkError = nil
        await access.signIn()
        guard account.isAuthenticated, activeStore.distribution == .appStore else { return }
        do {
            try await activeStore.link()
        } catch PixerateStoreError.linkedElsewhere {
            showMovePurchaseAlert = true
        } catch PixerateStoreError.unauthenticated, PixerateStoreError.customerSessionUnavailable {
            // No App Store customer session to link yet; ignore quietly.
        } catch where PixerateStoreError.isCancellation(error) {
            // Ignore cancellation
        } catch {
            linkError = error.localizedDescription
        }
    }

    private func confirmMoveLink() async {
        linkError = nil
        do {
            try await activeStore.link(confirmMove: true)
        } catch where PixerateStoreError.isCancellation(error) {
            // Ignore cancellation
        } catch {
            linkError = error.localizedDescription
        }
    }

    // MARK: - Privacy Section

    @ViewBuilder private var privacySection: some View {
        Section {
            Label("None of your writing is sent unless you have Swash Pro and the writing partner is on.", systemImage: "lock")
            Label("Swash sends only the paragraph you're writing and a little context around it, never the whole document, and never code blocks, math or tables.", systemImage: "text.alignleft")
            Label("Pixerate doesn't keep your text. It learns only which suggestions you kept or undid.", systemImage: "hand.raised")
            Label("Copyedit's fixes while you type, and its suggestions from Apple Intelligence, stay on this device and are free. Ghostwrite and suggestions from Pixerate are part of Swash Pro.", systemImage: "sparkles")
            Link("What the writing partner sends", destination: WritingPartnerPrivacy.url)
        } header: {
            Text("Writing Partner Privacy")
        }
        .font(.callout)
    }

    private var displayedStoreError: String? {
        guard let error = activeStore.lastError, !error.isCancellation else { return nil }
        return error.errorDescription
    }

    private var displayedAccountError: String? {
        if let linkError, !PixerateStoreError.isCancellationMessage(linkError) {
            return linkError
        }
        if let error = account.error, !PixerateStoreError.isCancellationMessage(error) {
            return error
        }
        return nil
    }

    private var proFeatures: [String] {
        Self.proFeatures()
    }

    /// The writing partner's pause tier runs on iPhone and iPad too (#109); Quick Note is Mac-only.
    /// Vocabulary and house style are kept on the server per Pixerate user or team, so they need a
    /// Pixerate account; keeping them in iCloud for people without one isn't built yet
    /// (Pixerate/pixerate#719). Say so here and in `SwashProBenefits.more` until it is.
    static func proFeatures() -> [String] {
        #if os(iOS)
        return [
            "Ghostwrite: prose rewritten and filled out in place when you pause",
            "Paragraph structure and grammar suggestions when you pause",
            "Your vocabulary and house style across devices, with a Pixerate account",
            "Quick Note tidy-up on pause or save, on the Mac"
        ]
        #else
        return [
            "Ghostwrite: prose rewritten and filled out in place when you pause",
            "Paragraph structure and grammar suggestions when you pause",
            "Quick Note tidy-up on pause or save",
            "Your vocabulary and house style across devices, with a Pixerate account"
        ]
        #endif
    }
}

/// What the Swash Pro sheet lists: Copyedit's capabilities where Apple Intelligence can't provide
/// it, Ghostwrite's, then the rest, said as what Swash Pro adds beyond Apple Intelligence where the
/// device has it.
enum SwashProBenefits {
    static let copyedit = [
        "Fixes spelling, capitals and punctuation as you type",
        "Catches wrong words and grammar in each sentence when you pause",
        "Formats Markdown lists, quotes and headings as you write"
    ]

    /// Copyedit doesn't need Swash Pro where Apple Intelligence is on.
    static var copyeditFooter: String {
        #if os(macOS)
        "Copyedit is also free on Macs with Apple Intelligence turned on in System Settings."
        #else
        "Copyedit is also free on devices with Apple Intelligence turned on in Settings."
        #endif
    }

    static let ghostwrite = [
        "Rewrites rough notes as finished prose when you pause",
        "Fills out shorthand, names and punctuation in your own style",
        "Every rewrite is its own undo step, and the partner learns from what you undo"
    ]

    static func more(onDevice: Bool) -> [String] {
        // Without Apple Intelligence the Copyedit section already covers grammar on a pause
        var lines = onDevice ? ["Grammar and style suggestions beyond spelling and wrong words"] : []
        lines += [
            onDevice ? "Structure the device can't suggest: titles, quotes, callouts and math"
                     : "Paragraph structure: lists, headings, titles, quotes, callouts and math",
            onDevice ? "With a Pixerate account, remembers your vocabulary and house style across devices"
                     : "Your vocabulary and house style across devices, with a Pixerate account"
        ]
        #if os(macOS)
        lines.append("Quick Note tidy-up on pause or save")
        #else
        lines.append("Quick Note tidy-up on pause or save, on the Mac")
        #endif
        if onDevice { lines.append("Falls back to Apple Intelligence when you're offline") }
        return lines
    }
}

/// A mode's sample, played in the chosen partner style.
struct SwashProModeDemo: View {
    var mode: WritingPartnerMode = .ghostwrite
    @AppStorage(WritingPartnerDefaults.style) private var style = WritingPartnerDefaults.defaultStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(mode.summary)
                .fixedSize(horizontal: false, vertical: true)
            #if os(macOS)
            WritingPartnerStylePreview(style: style, level: mode)
                .frame(height: 64)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
            #else
            IOSWritingPartnerStylePreview(style: style, level: mode)
                .frame(height: 56)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 10))
            #endif
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(WritingPartnerPreviewScript.script(for: mode).accessibilityLabel)
    }
}

/// Standalone Swash Pro paywall sheet presented when a Pro-only feature (such as Ghostwrite) is
/// chosen without an active subscription (#268).
/// How the direct download sells Swash Pro: it can't use the App Store, so it opens pixerate.com's
/// pricing page (#405), signed in when the person is. Shown only outside the App Store build.
struct GetSwashProButton: View {
    var access: PixerateAccess = .shared

    @Environment(\.openURL) private var openURL
    @State private var isOpening = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                isOpening = true
                Task {
                    let url = await access.webPageURL(path: PixerateAccess.pricingPagePath)
                    isOpening = false
                    openURL(url)
                }
            } label: {
                HStack {
                    Text("Get Swash Pro…")
                    if isOpening {
                        ProgressView().controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(isOpening)
            Text(access.account.isAuthenticated
                 ? "Opens pixerate.com to subscribe. Swash Pro turns on here when you have."
                 : "Opens pixerate.com. Subscribe with a Pixerate account, then sign in here with the same account.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct SwashProPaywallSheet: View {
    var access: PixerateAccess = .shared
    var onUnlocked: (@MainActor () -> Void)?
    var onDismiss: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @State private var signInError: String?

    private var activeStore: PixerateStore { access.store }
    private var account: PixerateAccountClient { access.account }
    /// Whether Copyedit's on-device tier (Apple Intelligence) can run here, so the sheet says what
    /// Swash Pro adds beyond it.
    var hasAppleIntelligence: Bool = WritingBandleaderFactory.isOnDeviceAvailable()

    private func close() {
        if let onDismiss {
            onDismiss()
        } else {
            dismiss()
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                // Without Apple Intelligence, Copyedit comes with Swash Pro too, and it's likely
                // what was just chosen
                if !hasAppleIntelligence {
                    Section {
                        SwashProModeDemo(mode: .copyedit)
                        ForEach(SwashProBenefits.copyedit, id: \.self) { line in
                            Label(line, systemImage: "checkmark")
                        }
                    } header: {
                        Text("Copyedit")
                    } footer: {
                        Text(SwashProBenefits.copyeditFooter)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                // Ghostwrite, playing its sample: it's what Swash Pro is mostly for
                Section {
                    SwashProModeDemo(mode: .ghostwrite)
                    ForEach(SwashProBenefits.ghostwrite, id: \.self) { line in
                        Label(line, systemImage: "checkmark")
                    }
                } header: {
                    Text("Ghostwrite")
                }

                Section {
                    ForEach(SwashProBenefits.more(onDevice: hasAppleIntelligence), id: \.self) { line in
                        Label(line, systemImage: "checkmark")
                    }
                } header: {
                    Text(hasAppleIntelligence ? "Beyond Apple Intelligence" : "Also with Swash Pro")
                } footer: {
                    if hasAppleIntelligence {
                        Text("Without Swash Pro, Copyedit uses Apple Intelligence on this device when you pause.")
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                Section {
                    PixerateProPaywall(
                        store: activeStore,
                        title: "Swash Pro",
                        features: [],
                        termsURL: PixerateAccess.termsURL,
                        privacyURL: PixerateAccess.privacyURL,
                        directMessage: PixerateAccountSections.directDistributionMessage
                    )
                    if activeStore.distribution == .direct {
                        GetSwashProButton(access: access)
                    }
                }

                if !account.isAuthenticated {
                    Section {
                        if account.isAuthenticating {
                            HStack {
                                ProgressView().controlSize(.small)
                                Text("Waiting for Pixerate…")
                                Spacer()
                                Button("Cancel") { account.cancelSignIn() }
                            }
                        } else {
                            HStack {
                                Text("Have a Pixerate account?")
                                    .foregroundStyle(.secondary)
                                Spacer()
                                Button("Sign In with Pixerate…") {
                                    Task { await signInAndLink() }
                                }
                            }
                        }
                        if let error = displayedError {
                            Text(error)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            .frame(minWidth: 420, idealWidth: 460, minHeight: 360)
            #else
            .navigationTitle("Swash Pro")
            .navigationBarTitleDisplayMode(.inline)
            .horizontalBarsOnly()
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { close() }
                }
            }
        }
        .task {
            guard !access.isPreview else { return }
            await access.start()
        }
        .onChange(of: access.isSubscribed) { _, subscribed in
            if subscribed {
                onUnlocked?()
                close()
            }
        }
    }

    private var displayedError: String? {
        if let signInError, !PixerateStoreError.isCancellationMessage(signInError) {
            return signInError
        }
        if let error = account.error, !PixerateStoreError.isCancellationMessage(error) {
            return error
        }
        return nil
    }

    private func signInAndLink() async {
        signInError = nil
        await access.signIn()
        guard account.isAuthenticated, activeStore.distribution == .appStore else { return }
        do {
            try await activeStore.link()
        } catch PixerateStoreError.unauthenticated, PixerateStoreError.customerSessionUnavailable {
            // No App Store customer session to link yet; ignore quietly.
        } catch where PixerateStoreError.isCancellation(error) {
            // Ignore cancellation
        } catch {
            signInError = error.localizedDescription
        }
    }
}

/// Presents `SwashProPaywallSheet` over the active window or view controller (#268).
@MainActor
enum SwashProPaywallPresenter {
    static func present(access: PixerateAccess? = nil, onUnlocked: (@MainActor () -> Void)? = nil) {
        let access = access ?? .shared
        if access.isSubscribed {
            onUnlocked?()
            return
        }
        #if os(macOS)
        guard let targetWindow = NSApp.keyWindow ?? NSApp.mainWindow ?? NSApp.windows.first(where: { $0.isVisible }) else {
            return
        }
        var sheetWindow: NSWindow?
        let closeSheet: () -> Void = {
            guard let sheet = sheetWindow else { return }
            targetWindow.endSheet(sheet)
            sheetWindow = nil
        }
        let controller = NSHostingController(rootView: SwashProPaywallSheet(
            access: access,
            onUnlocked: onUnlocked,
            onDismiss: closeSheet
        ))
        let window = NSWindow(contentViewController: controller)
        window.styleMask = [.titled, .closable]
        sheetWindow = window
        targetWindow.beginSheet(window)
        #elseif os(iOS)
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        guard let root = scene?.windows.first(where: { $0.isKeyWindow })?.rootViewController ?? scene?.windows.first?.rootViewController else {
            return
        }
        var top = root
        while let next = top.presentedViewController {
            top = next
        }
        let hosting = UIHostingController(rootView: SwashProPaywallSheet(access: access, onUnlocked: onUnlocked))
        top.present(hosting, animated: true)
        #endif
    }
}

// MARK: - Previews

#if DEBUG
/// One entitlement from one source, as `GET /api/me/entitlements` reports it.
private func previewEntitlements(
    _ entitlement: String,
    source: String,
    ownership: String? = nil,
    supportId: String = "SWSH-4X9Q"
) -> PixerateEntitlements {
    PixerateEntitlements(
        entitlements: entitlement == PixerateEntitlement.pixeratePro
            ? [PixerateEntitlement.pixeratePro, PixerateEntitlement.swashPro]
            : [entitlement],
        grants: [
            PixerateEntitlementGrant(
                entitlement: entitlement,
                source: source,
                via: source == "app_store" ? "customer" : "team",
                productId: source == "app_store" ? "com.pixerate.swash.pro.monthly" : nil,
                ownership: ownership
            )
        ],
        supportId: supportId
    )
}

private let previewUser = AuthUser(
    id: "user_preview",
    email: "writer@example.com",
    displayName: "Ada Writer"
)

private let previewTeams = [
    Team(id: "team_preview", name: "Ada's Team", ownerId: "user_preview"),
    Team(id: "team_studio", name: "Studio", ownerId: "someone_else")
]

/// The account sections in a grouped form, as Settings shows them.
private struct AccountSectionsPreview: View {
    var access: PixerateAccess
    var signedIn = false

    var body: some View {
        Form {
            PixerateAccountSections(
                access: access,
                previewSignedInUser: signedIn ? previewUser : nil,
                previewSignedInTeams: signedIn ? previewTeams : []
            )
        }
        .formStyle(.grouped)
        .frame(minWidth: 420, minHeight: 520)
    }
}

#Preview("Free (paywall)") {
    AccountSectionsPreview(access: .preview(distribution: .appStore))
}

#Preview("Swash Pro") {
    AccountSectionsPreview(
        access: .preview(
            entitlements: previewEntitlements(
                PixerateEntitlement.swashPro,
                source: "app_store",
                ownership: "PURCHASED"
            )
        )
    )
}

#Preview("Swash Pro, shared by family") {
    AccountSectionsPreview(
        access: .preview(
            entitlements: previewEntitlements(
                PixerateEntitlement.swashPro,
                source: "app_store",
                ownership: "FAMILY_SHARED"
            )
        )
    )
}

#Preview("Included with Pixerate Pro") {
    AccountSectionsPreview(
        access: .preview(
            entitlements: previewEntitlements(PixerateEntitlement.pixeratePro, source: "plan"),
            signedIn: true
        ),
        signedIn: true
    )
}

#Preview("Swash Pro bought on pixerate.com") {
    AccountSectionsPreview(
        access: .preview(
            entitlements: previewEntitlements(PixerateEntitlement.swashPro, source: "plan"),
            signedIn: true
        ),
        signedIn: true
    )
}

#Preview("Complimentary") {
    AccountSectionsPreview(
        access: .preview(
            entitlements: previewEntitlements(PixerateEntitlement.pixeratePro, source: "complimentary"),
            signedIn: true
        ),
        signedIn: true
    )
}

#Preview("Direct download, signed out") {
    AccountSectionsPreview(
        access: .preview(distribution: .direct, entitlements: PixerateEntitlements())
    )
}

#Preview("Signed in with Swash Pro", traits: .sizeThatFitsLayout) {
    AccountSectionsPreview(
        access: .preview(
            entitlements: previewEntitlements(
                PixerateEntitlement.swashPro,
                source: "app_store",
                ownership: "PURCHASED"
            ),
            signedIn: true
        ),
        signedIn: true
    )
    .preferredColorScheme(.dark)
}
#endif

#Preview("Swash Pro sheet, with Apple Intelligence") {
    SwashProPaywallSheet(access: .preview(distribution: .appStore), hasAppleIntelligence: true)
}

#Preview("Swash Pro sheet, without Apple Intelligence") {
    SwashProPaywallSheet(access: .preview(distribution: .appStore), hasAppleIntelligence: false)
}

#Preview("Swash Pro sheet, direct download") {
    SwashProPaywallSheet(access: .preview(distribution: .direct), hasAppleIntelligence: true)
}

#Preview("Get Swash Pro button", traits: .sizeThatFitsLayout) {
    @Previewable @State var signedIn = false
    Form {
        Toggle("Signed in", isOn: $signedIn)
        GetSwashProButton(access: .preview(distribution: .direct, signedIn: signedIn))
    }
    .formStyle(.grouped)
}
