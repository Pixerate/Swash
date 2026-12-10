//
//  PixerateStoreKitTests.swift
//  SwashiOSTests
//
//  Verifies PixerateAccount 0.4.0 behaviour on iPadOS/iOS: background errors stay out of
//  `lastError`, `.customerSessionUnavailable` is handled, and `.storekit` test purchases unlock
//  Pro locally via `hasLocalTestPro`.
//

import Foundation
import PixerateAccount
import PixerateStore
import StoreKit
import StoreKitTest
import XCTest
@testable import Swash

private final class MockAccountURLProtocol: URLProtocol {
    nonisolated(unsafe) static var seenPaths: [String] = []
    nonisolated(unsafe) static var handler: @Sendable (URLRequest) -> (Int, String) = { _ in (404, #"{"message":"Not Found"}"#) }

    override nonisolated class func canInit(with request: URLRequest) -> Bool { true }
    override nonisolated class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override nonisolated func stopLoading() {}

    override nonisolated func startLoading() {
        let url = request.url ?? URL(string: "https://pixerate.test")!
        Self.seenPaths.append(url.path)
        let (status, body) = Self.handler(request)
        let response = HTTPURLResponse(
            url: url,
            statusCode: status,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private struct StubStoreKitClient: PixerateStoreKitClient {
    var appTransaction: String? = "jws_app_tx"
    var isXcodeTestEnvironment: Bool = false

    func appTransactionJWS() async -> String? { appTransaction }

    func products(for ids: [String]) async throws -> [PixerateStoreProduct] {
        PixerateAccess.previewProducts.filter { ids.contains($0.id) }
    }

    func purchase(productId: String) async throws -> PixeratePurchaseOutcome {
        .purchased(
            PixerateStoreTransaction(
                id: 77,
                originalId: 77,
                productId: productId,
                jwsRepresentation: "jws_stub_\(productId)",
                isXcodeTestEnvironment: isXcodeTestEnvironment
            )
        )
    }

    func sync() async throws {}
    func currentEntitlements() async -> [PixerateStoreTransaction] { [] }
    func unfinishedTransactions() async -> [PixerateStoreTransaction] { [] }
    func transactionUpdates() -> AsyncStream<PixerateStoreTransaction> {
        AsyncStream { $0.finish() }
    }
}

/// Resumes a continuation once, from whichever of two tasks finishes first.
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Error>?

    init(_ continuation: CheckedContinuation<T?, Error>) { self.continuation = continuation }

    func resume(with result: Result<T?, Error>) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }
}

/// StoreKit in the simulator sometimes never answers, and then the test hung CI for hours
/// (GOTCHAS #181). Waits at most `seconds` for `operation` and returns nil if it hasn't finished.
/// StoreKit's calls can't be cancelled, so the operation is left running.
@MainActor
private func awaitStoreKit<T: Sendable>(
    seconds: Double,
    _ operation: @escaping @MainActor () async throws -> T
) async throws -> T? {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T?, Error>) in
        let once = ResumeOnce(continuation)
        Task { @MainActor in
            do { once.resume(with: .success(try await operation())) } catch { once.resume(with: .failure(error)) }
        }
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            once.resume(with: .success(nil))
        }
    }
}

@MainActor
final class PixerateStoreKitTests: XCTestCase {
    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockAccountURLProtocol.self]
        return URLSession(configuration: config)
    }

    private func makeAccess(
        storeKit: any PixerateStoreKitClient,
        trustLocalTestTransactions: Bool = true
    ) -> PixerateAccess {
        let session = makeSession()
        let account = PixerateAccountClient(
            baseURL: URL(string: "https://pixerate.test")!,
            tokenStore: InMemoryTokenStore(),
            session: session
        )
        return PixerateAccess(
            account: account,
            session: session,
            distributionMode: .fixed(.appStore),
            trustLocalTestTransactions: trustLocalTestTransactions,
            storeKit: storeKit,
            sessionStore: InMemoryCustomerSessionStore()
        )
    }

    func testBackgroundFailuresDoNotPopulateLastError() async {
        MockAccountURLProtocol.seenPaths = []
        MockAccountURLProtocol.handler = { _ in (404, #"{"message":"Not Found"}"#) }

        let access = makeAccess(storeKit: StubStoreKitClient(), trustLocalTestTransactions: false)
        await access.start()

        XCTAssertNil(access.store.lastError)
        XCTAssertEqual(
            access.store.backgroundError,
            .serverRejected(status: 404, code: nil, message: "Not Found")
        )

        await access.refresh()
        XCTAssertNil(access.store.lastError)
    }

    func testPurchaseWithoutCustomerSessionSetsCustomerSessionUnavailable() async {
        MockAccountURLProtocol.seenPaths = []
        MockAccountURLProtocol.handler = { _ in (404, #"{"message":"Not Found"}"#) }

        let access = makeAccess(storeKit: StubStoreKitClient(isXcodeTestEnvironment: false), trustLocalTestTransactions: false)
        await access.start()

        let bought = await access.store.buy("com.pixerate.swash.pro.monthly")
        XCTAssertFalse(bought)
        XCTAssertEqual(access.store.lastError, .customerSessionUnavailable)
        XCTAssertFalse((access.store.lastError?.errorDescription ?? "").isEmpty)
    }

    func testXcodeEnvironmentTransactionUnlocksProLocally() async {
        MockAccountURLProtocol.seenPaths = []
        MockAccountURLProtocol.handler = { _ in (404, #"{"message":"Not Found"}"#) }

        let access = makeAccess(storeKit: StubStoreKitClient(isXcodeTestEnvironment: true), trustLocalTestTransactions: true)
        await access.start()

        let bought = await access.store.buy("com.pixerate.swash.pro.monthly")
        XCTAssertTrue(bought)
        XCTAssertTrue(access.store.hasLocalTestPro)
        XCTAssertTrue(access.isSubscribed)
        XCTAssertEqual(access.store.proSource, .appStore(familyShared: false))
        XCTAssertNil(access.store.lastError)
        XCTAssertFalse(MockAccountURLProtocol.seenPaths.contains("/api/billing/apple/verify"))
    }

    /// What a purchase through `Swash.storekit` leaves behind, for the tests that then expire or
    /// refund it.
    private struct LocalPurchase {
        let skSession: SKTestSession
        let access: PixerateAccess
        let transaction: StoreKit.Transaction
        let storeKitWait: Double
    }

    /// Buys Swash Pro monthly through an `SKTestSession` on `Swash.storekit`, checks that it
    /// unlocks Pro locally, and returns the session for the caller to clear. Skips when StoreKit
    /// testing isn't available or doesn't answer (GOTCHAS #181, #184).
    private func purchaseThroughTestSession() async throws -> LocalPurchase {
        let storeKitURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Swash/Swash.storekit")
        guard FileManager.default.fileExists(atPath: storeKitURL.path) else {
            throw XCTSkip("Swash.storekit not accessible from simulator test runner")
        }

        let skSession: SKTestSession
        do {
            skSession = try SKTestSession(contentsOf: storeKitURL)
        } catch {
            throw XCTSkip("Local StoreKit testing unavailable: \(error)")
        }
        skSession.disableDialogs = true
        skSession.clearTransactions()

        let liveClient = LiveStoreKitClient()
        let storeKitWait = 60.0
        // Names the call that went unanswered. On CI it has been AppleMediaServices (amsaccountsd)
        // stalling under StoreKit, not Swash (GOTCHAS #184)
        func silent(_ call: String) -> String {
            "StoreKit didn't answer \(call) within \(Int(storeKitWait)) seconds on this device (GOTCHAS #181, #184)"
        }
        let products: [PixerateStoreProduct]
        do {
            guard let answer = try await awaitStoreKit(seconds: storeKitWait, {
                try await liveClient.products(for: PixerateAccess.proProductIds)
            }) else { throw XCTSkip(silent("Product.products(for:)")) }
            products = answer
        } catch let skip as XCTSkip {
            throw skip
        } catch {
            throw XCTSkip("StoreKit products unavailable: \(error)")
        }
        guard !products.isEmpty else {
            throw XCTSkip("StoreKit returned no products in this environment")
        }

        MockAccountURLProtocol.seenPaths = []
        MockAccountURLProtocol.handler = { _ in (404, #"{"message":"Not Found"}"#) }

        let access = makeAccess(storeKit: liveClient, trustLocalTestTransactions: true)
        guard try await awaitStoreKit(seconds: storeKitWait, { await access.start() }) != nil else {
            throw XCTSkip(silent("PixerateAccess.start() (entitlements and unfinished transactions)"))
        }

        // Bought through the test session, not `Product.purchase()`, so no purchase sheet can come
        // up. A configuration an `SKTestSession` sets only reaches app processes launched after
        // it, and survives reinstalling but not uninstalling, so a freshly installed host app
        // (every CI run) is still on the App Store sandbox. There `Product.purchase()` put up a
        // "Sign in to Apple Account" alert that no one answers, which stalled this test and kept the
        // scene inactive for the tests after it (GOTCHAS #184). CI runs this test once on its own
        // first, so the full run's host app launches with Swash.storekit. `PixerateStore.buy`
        // itself is covered with a stub client above.
        let productId = "com.pixerate.swash.pro.monthly"
        // On macOS `SKTestSession.buyProduct` fails inside StoreKit (`SKInternalErrorDomain` 2 or 12)
        // while `Product.purchase()` works: the host app runs in the Xcode environment there, and
        // `disableDialogs` keeps the purchase sheet away (GOTCHAS #192).
        #if os(macOS)
        // A host app launched before Swash.storekit was set for it is on the App Store sandbox, where
        // `Product.purchase()` waits for an Apple Account sign-in no one answers (a fresh CI runner).
        // Its app transaction says which environment it's in, so skip at once rather than hang.
        let appEnvironment = try? await awaitStoreKit(seconds: 15, { () async -> String in
            guard let result = try? await StoreKit.AppTransaction.shared else { return "none" }
            return result.unsafePayloadValue.environment.rawValue
        })
        print("PixerateStoreKitTests: host app's StoreKit environment is \(appEnvironment ?? "unanswered")")
        guard appEnvironment == StoreKit.AppStore.Environment.xcode.rawValue else {
            throw XCTSkip("This app process's StoreKit is \(appEnvironment ?? "unanswered"), not Xcode: it was launched before Swash.storekit was set for it; run the test again (GOTCHAS #192)")
        }
        guard let transaction = try await awaitStoreKit(seconds: storeKitWait, { () async throws -> StoreKit.Transaction in
            guard let product = try await StoreKit.Product.products(for: [productId]).first else {
                throw XCTSkip("StoreKit returned no \(productId)")
            }
            guard case .success(.verified(let transaction)) = try await product.purchase() else {
                throw XCTSkip("Product.purchase() didn't return a verified transaction")
            }
            return transaction
        }) else { throw XCTSkip(silent("Product.purchase()")) }
        #else
        guard let transaction = try await awaitStoreKit(seconds: storeKitWait, {
            try await skSession.buyProduct(identifier: productId, options: [])
        }) else { throw XCTSkip(silent("SKTestSession.buyProduct")) }
        #endif
        XCTAssertEqual(transaction.environment, .xcode)
        // A purchase takes a moment to show up in the current entitlements on macOS.
        guard let seen = try await awaitStoreKit(seconds: storeKitWait, { () async -> Bool in
            for _ in 0..<20 {
                if await liveClient.currentEntitlements().contains(where: { $0.productId == productId }) { return true }
                try? await Task.sleep(for: .milliseconds(250))
            }
            return false
        }) else { throw XCTSkip(silent("Transaction.currentEntitlements")) }
        guard seen else {
            throw XCTSkip("This app process was launched before Swash.storekit was set for it, so its StoreKit is the App Store sandbox (a fresh install); run the test again (GOTCHAS #184)")
        }
        guard try await awaitStoreKit(seconds: storeKitWait, { await access.refresh() }) != nil else {
            throw XCTSkip(silent("PixerateAccess.refresh() (current entitlements)"))
        }
        XCTAssertTrue(access.store.hasLocalTestPro)
        XCTAssertTrue(access.isSubscribed)
        XCTAssertEqual(access.store.proSource, .appStore(familyShared: false))
        XCTAssertNil(access.store.lastError)
        XCTAssertFalse(MockAccountURLProtocol.seenPaths.contains("/api/billing/apple/verify"))
        return LocalPurchase(skSession: skSession, access: access, transaction: transaction, storeKitWait: storeKitWait)
    }

    /// Waits until StoreKit itself no longer lists the subscription among the current
    /// entitlements (an expiry or refund through `SKTestSession` takes a few seconds to apply),
    /// then refreshes, so the check is on where Swash settles rather than on StoreKit's lag.
    private func settle(_ purchase: LocalPurchase) async throws {
        let productId = purchase.transaction.productID
        let deadline = Date().addingTimeInterval(purchase.storeKitWait)
        while await LiveStoreKitClient().currentEntitlements().contains(where: { $0.productId == productId }) {
            guard Date() < deadline else {
                throw XCTSkip("StoreKit still listed \(productId) as current \(Int(purchase.storeKitWait)) seconds after it was expired or refunded")
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        guard try await awaitStoreKit(seconds: purchase.storeKitWait, { await purchase.access.refresh() }) != nil else {
            throw XCTSkip("StoreKit didn't answer PixerateAccess.refresh() within \(Int(purchase.storeKitWait)) seconds (GOTCHAS #181, #184)")
        }
    }

    func testStoreKitConfigurationPurchaseUnlocksProLocally() async throws {
        let purchase = try await purchaseThroughTestSession()
        purchase.skSession.clearTransactions()
    }

    /// An expired subscription no longer unlocks Pro (#405: "Expiry and refund remove access").
    func testExpiredSubscriptionRemovesLocalPro() async throws {
        let purchase = try await purchaseThroughTestSession()
        defer { purchase.skSession.clearTransactions() }
        try purchase.skSession.expireSubscription(productIdentifier: purchase.transaction.productID)
        try await settle(purchase)
        XCTAssertFalse(purchase.access.store.hasLocalTestPro, "an expired subscription still unlocks Pro")
        XCTAssertFalse(purchase.access.isSubscribed)
    }

    /// A refunded subscription no longer unlocks Pro (#405: "Expiry and refund remove access").
    func testRefundedSubscriptionRemovesLocalPro() async throws {
        let purchase = try await purchaseThroughTestSession()
        defer { purchase.skSession.clearTransactions() }
        try purchase.skSession.refundTransaction(identifier: UInt(purchase.transaction.id))
        try await settle(purchase)
        XCTAssertFalse(purchase.access.store.hasLocalTestPro, "a refunded subscription still unlocks Pro")
        XCTAssertFalse(purchase.access.isSubscribed)
    }
}
