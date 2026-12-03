//
//  PixerateAccess.swift
//  Swash
//
//  Swash Pro and the optional Pixerate account (#60, #149). Basic features work without an account
//  or subscription. Buying Swash Pro in the App Store (or sharing it through Family Sharing)
//  unlocks the writing partner's server features (#61) with no Pixerate account required; signing
//  in to a Pixerate account is optional and also unlocks Pro for people with Pixerate Pro or a
//  complimentary grant (including in the direct-download Mac build). Every request to the server
//  goes through `PixerateAccess.post`, which delegates gating (`401`/`402`/`429`) to `PixerateStore`.
//

import Foundation
import Observation
import PixerateAccount
import PixerateStore
#if canImport(UIKit)
import UIKit
#endif

nonisolated enum PixerateDefaults {
    /// Overrides the server address (for a local Pixerate server). `PIXERATE_URL` in the
    /// environment wins over it.
    static let baseURL = PixerateServerDefaults.baseURLDefaultsKey
    static let defaultBaseURL = PixerateServerDefaults.defaultBaseURL
}

/// Why `PixerateAccess.post` sent nothing, or what the server refused.
typealias PixerateRefusal = PixerateRequestRefusal

extension PixerateStore {
    static var shared: PixerateStore { PixerateAccess.shared.store }
}

@MainActor
@Observable
final class PixerateAccess {
    nonisolated static let clientId = "swash"
    nonisolated static let callbackScheme = "swash"
    nonisolated static let proProductIds = [
        "com.pixerate.swash.pro.monthly",
        "com.pixerate.swash.pro.yearly"
    ]
    nonisolated static let termsURL = URL(string: "https://pixerate.com/terms")!
    nonisolated static let privacyURL = URL(string: "https://pixerate.com/privacy")!
    /// The account's page on pixerate.com, and the page that deletes the account.
    nonisolated static let accountPagePath = "/settings/account"
    nonisolated static let deleteAccountPagePath = "/settings/account/delete"

    nonisolated static var defaultDistributionMode: PixerateDistributionMode {
        #if APP_STORE || DEBUG
        return .fixed(.appStore)
        #else
        return .automatic
        #endif
    }

    nonisolated static var defaultTrustLocalTestTransactions: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    static let shared = PixerateAccess.make()

    let account: PixerateAccountClient
    let store: PixerateStore
    let isPreview: Bool

    /// Whether a feature that uses the server is on. Off until the writing partner (#61) sets it,
    /// so nothing can be sent by default.
    @ObservationIgnored var isFeatureEnabled: () -> Bool = { false }

    /// Set after the server reports the customer or account needs Pro. Cleared by `refresh()` or a
    /// request that succeeds.
    var needsSubscription: Bool { store.needsSubscription }
    /// Set after `start()` or `refresh()` has completed an entitlement check.
    private(set) var hasLoadedEntitlements: Bool = false
    /// Called when subscription or entitlement-load state changes so app-wide bridges stay in sync.
    @ObservationIgnored var onEntitlementsChange: ((_ isSubscribed: Bool, _ hasLoadedEntitlements: Bool) -> Void)?
    /// Set after the server asks Swash to wait (HTTP 429).
    var pausedUntil: Date? { store.pausedUntil }

    var isSignedOut: Bool {
        account.token == nil || !account.isAuthenticated
    }

    var isRateLimited: Bool {
        store.isRateLimited
    }

    var fuelBalance: Int {
        account.fuelBalance
    }

    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private let session: URLSession

    init(
        account: PixerateAccountClient,
        store: PixerateStore? = nil,
        session: URLSession = .shared,
        distributionMode: PixerateDistributionMode = PixerateAccess.defaultDistributionMode,
        trustLocalTestTransactions: Bool = PixerateAccess.defaultTrustLocalTestTransactions,
        storeKit: (any PixerateStoreKitClient)? = nil,
        sessionStore: (any PixerateCustomerSessionStore)? = nil,
        isPreview: Bool = false,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.account = account
        self.isPreview = isPreview
        self.now = now
        self.session = session
        if let store {
            self.store = store
        } else {
            let config = PixerateStoreConfiguration(
                baseURL: account.baseURL,
                productIds: Self.proProductIds,
                appEntitlement: PixerateEntitlement.swashPro,
                bundleIdentifier: Bundle.main.bundleIdentifier ?? "com.pixerate.swash",
                distributionMode: distributionMode,
                trustLocalTestTransactions: trustLocalTestTransactions
            )
            self.store = PixerateStore(
                configuration: config,
                account: account,
                storeKit: storeKit ?? LiveStoreKitClient(),
                transport: URLSessionTransport(session: session),
                sessionStore: sessionStore,
                now: now
            )
        }
    }

    // MARK: Server address

    /// `PIXERATE_URL` from the environment, else the `pixerateBaseURL` default, else pixerate.com.
    nonisolated static func baseURL(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> URL {
        PixerateStoreConfiguration.resolveBaseURL(
            environment: environment,
            defaults: defaults,
            defaultsKey: PixerateDefaults.baseURL,
            fallback: PixerateDefaults.defaultBaseURL
        )
    }

    /// The app's instance. Debug builds accept `--demo-auth` (signed in to a fake server),
    /// `--demo-pro` (signed-out App Store customer with Swash Pro), and `--demo-unauth`
    /// (signed out, no Pro).
    static func make(arguments: [String] = ProcessInfo.processInfo.arguments) -> PixerateAccess {
        #if DEBUG
        if let mode = PixerateDemoMode.parse(arguments: arguments) {
            let config = PixerateStoreConfiguration(
                baseURL: PixerateDefaults.defaultBaseURL,
                productIds: proProductIds,
                appEntitlement: PixerateEntitlement.swashPro,
                bundleIdentifier: mode == .pro ? "com.pixerate.swash.demo-pro" : "com.pixerate.swash.demo",
                distributionMode: .fixed(.appStore)
            )
            let demo = PixerateStore.demo(
                mode,
                configuration: config,
                products: previewProducts,
                supportId: "DEMO-SWSH"
            )
            let access = PixerateAccess(
                account: demo.account,
                store: demo.store,
                session: demo.session,
                distributionMode: .fixed(.appStore)
            )
            if mode == .pro {
                Task { await access.refresh() }
            }
            return access
        }
        #endif
        let url = baseURL()
        return PixerateAccess(account: PixerateAccountClient(baseURL: url))
    }

    // MARK: Launch & Account

    /// Restores any saved Pixerate account session, starts `PixerateStore` (resolving distribution,
    /// minting the App Store customer session, loading StoreKit products, and fetching entitlements).
    func start() async {
        guard !isPreview else { return }
        if account.token != nil {
            await account.restoreSession()
        }
        store.resetRefusals()
        await store.start()
        hasLoadedEntitlements = true
        notifyEntitlementsChange()
    }

    /// Starts the shared store and refreshes entitlements at app launch.
    static func startAtLaunch() {
        Task { @MainActor in
            await shared.start()
        }
    }

    /// Shows Pixerate's sign-in sheet. Cancelling sets no error.
    func signIn(presenter: (any PixerateWebAuthPresenter)? = nil) async {
        guard !isPreview else { return }
        await account.signInWithApp(
            clientId: Self.clientId,
            callbackScheme: Self.callbackScheme,
            deviceName: Self.deviceName,
            presenter: presenter
        )
        if account.isAuthenticated {
            await store.accountDidChange()
            hasLoadedEntitlements = true
            notifyEntitlementsChange()
        }
    }

    /// Reloads the person and their teams (if signed in) and refreshes entitlements.
    /// When neither an account token nor an App Store customer session is stored, it sends nothing.
    func refresh() async {
        guard !isPreview else { return }
        if account.token != nil {
            await account.restoreSession()
        }
        store.resetRefusals()
        await store.refreshEntitlements()
        hasLoadedEntitlements = true
        notifyEntitlementsChange()
    }

    func signOut() {
        account.signOut()
        store.resetRefusals()
        notifyEntitlementsChange()
        guard !isPreview else { return }
        Task {
            await store.accountDidChange()
            notifyEntitlementsChange()
        }
    }

    // MARK: Website

    /// `path` on the Pixerate website, opened signed in as this account when it can be: the app's
    /// key buys a one-time link to `/auth/handoff` (`POST /api/auth/handoff`) whose code sits in
    /// the fragment and works once, for 60 seconds, so the key itself never goes in a URL. Signed
    /// out, or when the server refuses, it's the plain page, where the person can sign in.
    func webPageURL(path: String) async -> URL {
        let plain = Self.webURL(baseURL: account.baseURL, path: path)
        guard !isPreview, account.isAuthenticated,
              let body = try? JSONSerialization.data(withJSONObject: ["returnTo": path]),
              let request = try? account.authorizedRequest(path: "/api/auth/handoff", method: "POST", body: body),
              case let (data, response)? = await Self.load(request, session: session),
              let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status),
              let raw = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["url"] as? String,
              let url = URL(string: raw),
              Self.isHandoffURL(url, baseURL: account.baseURL) else {
            return plain
        }
        return url
    }

    private static func load(_ request: URLRequest, session: URLSession) async -> (Data, URLResponse)? {
        try? await session.data(for: request)
    }

    nonisolated static func webURL(baseURL: URL, path: String) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = path
        components?.query = nil
        components?.fragment = nil
        return components?.url ?? baseURL
    }

    /// Only the website's own handoff page, with its code, is opened, whatever the server says.
    nonisolated static func isHandoffURL(_ url: URL, baseURL: URL) -> Bool {
        url.scheme?.lowercased() == baseURL.scheme?.lowercased()
            && url.host?.lowercased() == baseURL.host?.lowercased()
            && url.port == baseURL.port
            && url.path == "/auth/handoff"
            && url.query == nil
            && url.fragment?.isEmpty == false
    }

    func selectTeam(_ teamId: String) {
        account.selectTeam(teamId)
        store.resetRefusals()
        notifyEntitlementsChange()
        guard !isPreview else { return }
        Task {
            await store.accountDidChange()
            notifyEntitlementsChange()
        }
    }

    private func notifyEntitlementsChange() {
        onEntitlementsChange?(isSubscribed, hasLoadedEntitlements)
    }

    /// Labels the key on the person's Pixerate account. Only the kind of device, never its name.
    static var deviceName: String {
        #if os(macOS)
        return "Swash (Mac)"
        #else
        return UIDevice.current.userInterfaceIdiom == .pad ? "Swash (iPad)" : "Swash (iPhone)"
        #endif
    }

    // MARK: Plan & Entitlements

    /// Clears any transient StoreKit / purchase error from the active store.
    func clearLastError() {
        store.lastError = nil
    }

    /// Plans that never count as Pixerate Pro.
    nonisolated static let freePlanIds: Set<String> = ["free", ""]

    /// Where a team's plan comes from: `.billing` (paid plan), `.complimentary` (granted by Pixerate),
    /// or `nil` on the Basic plan or without a team.
    nonisolated enum PlanSource: Equatable { case billing, complimentary }

    nonisolated static func planSource(of team: Team?, at date: Date = Date()) -> PlanSource? {
        guard let team else { return nil }
        if !freePlanIds.contains(team.planId) { return .billing }
        if let grant = team.complimentary, !freePlanIds.contains(grant.planId), grant.isActive(at: date) {
            return .complimentary
        }
        return nil
    }

    /// Whether Swash Pro is unlocked (via the App Store, Family Sharing, Pixerate Pro, or a
    /// complimentary grant).
    var isSubscribed: Bool {
        store.hasActivePro
    }

    /// "Pro", "Pro (complimentary)" or "Basic".
    var planName: String {
        if isSubscribed {
            if store.proSource == .complimentary || Self.planSource(of: account.activeTeam, at: now()) == .complimentary {
                return "Pro (complimentary)"
            }
            return "Pro"
        }
        return "Basic"
    }

    // MARK: Requests

    /// POSTs `body` (JSON) to `path` on the Pixerate server carrying the App Store customer header
    /// (when available) and the Pixerate account bearer key (when signed in), and returns the
    /// response body. Throws `PixerateRefusal`, without sending anything to `path`, when
    /// unauthenticated, when the feature is off, without Swash Pro, or while rate-limited.
    /// `timeout` caps how long the request may take (default: the session's). The writing partner's
    /// pause tier passes a short one so a dropped connection falls back to the on-device partner
    /// at once rather than after a minute (#109).
    func post(path: String, body: Data, timeout: TimeInterval? = nil) async throws -> Data {
        do {
            return try await store.post(
                path: path,
                body: body,
                timeout: timeout,
                isFeatureEnabled: isFeatureEnabled
            )
        } catch {
            notifyEntitlementsChange()
            throw error
        }
    }

    // MARK: Previews

    /// Creates a preview `PixerateAccess` and `PixerateStore` that never touch StoreKit or the network.
    static func preview(
        distribution: PixerateDistribution = .appStore,
        products: [PixerateStoreProduct] = previewProducts,
        entitlements: PixerateEntitlements = PixerateEntitlements(supportId: "SWSH-4X9Q"),
        signedIn: Bool = false
    ) -> PixerateAccess {
        let account = PixerateAccountClient(
            baseURL: PixerateDefaults.defaultBaseURL,
            tokenStore: InMemoryTokenStore(
                token: signedIn ? "pix_live_preview" : nil,
                selectedTeamId: signedIn ? "team_preview" : nil
            )
        )
        let config = PixerateStoreConfiguration(
            baseURL: PixerateDefaults.defaultBaseURL,
            productIds: proProductIds,
            appEntitlement: PixerateEntitlement.swashPro,
            bundleIdentifier: "com.pixerate.swash.preview",
            distributionMode: .fixed(distribution)
        )
        let store = PixerateStore.preview(
            configuration: config,
            distribution: distribution,
            products: distribution == .appStore ? products : [],
            entitlements: entitlements
        )
        return PixerateAccess(
            account: account,
            store: store,
            distributionMode: .fixed(distribution),
            isPreview: true
        )
    }

    nonisolated static let previewProducts: [PixerateStoreProduct] = [
        PixerateStoreProduct(
            id: "com.pixerate.swash.pro.monthly",
            displayName: "Swash Pro Monthly",
            description: "Writing partner suggestions on pause, billed monthly",
            displayPrice: "$3.99",
            price: 3.99,
            periodDescription: "month",
            isFamilyShareable: true
        ),
        PixerateStoreProduct(
            id: "com.pixerate.swash.pro.yearly",
            displayName: "Swash Pro Yearly",
            description: "Writing partner suggestions on pause, billed yearly",
            displayPrice: "$29.99",
            price: 29.99,
            periodDescription: "year",
            isFamilyShareable: true
        )
    ]
}
