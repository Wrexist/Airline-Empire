import XCTest
import StoreKit
import StoreKitTest
import AirlineEmpireCore
@testable import AirlineEmpire

final class StoreKitPurchaseTests: XCTestCase {
    override func setUp() {
        super.setUp()
        executionTimeAllowance = 120
    }

    /// Whether this process has made its throwaway purchase yet.
    nonisolated(unsafe) private static var warmedUp = false

    /// CI-01: the first StoreKit purchase of a simulator session can come
    /// back *unverified* ("StoreKit Testing in Xcode" certificate is expired
    /// … failedToVerifyCertificateChain), and every later one verifies.
    /// `Entitlements` rightly refuses an unverified transaction, so whichever
    /// test ran first failed on the simulator's cold certificate, not on the
    /// app. One throwaway purchase per process takes that hit instead.
    override func setUp() async throws {
        try await super.setUp()
        guard !Self.warmedUp else { return }
        Self.warmedUp = true
        let store = try SKTestSession(configurationFileNamed: "AirlineEmpire")
        store.resetToDefaultState()
        store.disableDialogs = true
        store.clearTransactions()
        defer { store.clearTransactions(); store.resetToDefaultState() }
        guard let product = try await Product.products(
            for: [ProProduct.lifetime.rawValue]).first else { return }
        for _ in 0..<3 {
            if case .success(.verified(let transaction))? = try? await product.purchase() {
                await transaction.finish()
                return
            }
            try await Task.sleep(for: .milliseconds(200))
        }
    }

    /// Buys `tier` and waits until the game is unlocked. If the purchase did
    /// not unlock (a transaction that failed verification on a cold
    /// simulator certificate, CI-01), ownership is re-read for a few seconds
    /// and the purchase is made once more before the test judges it.
    @MainActor
    private func buy(_ tier: ProProduct, with entitlements: Entitlements) async throws {
        for attempt in 0..<2 {
            await entitlements.purchase(tier)
            for _ in 0..<30 {
                if entitlements.isPro { return }
                try await Task.sleep(for: .milliseconds(100))
                await entitlements.refreshEntitlement()
            }
            if attempt == 0 { print("StoreKitPurchaseTests: \(tier) did not unlock; buying again") }
        }
    }

    /// An owner with its own, empty defaults. `Entitlements` persists the
    /// paywall history and the last verified subscription; sharing
    /// `.standard` would let one test's weekly plan be assumed renewed in
    /// the next.
    @MainActor
    private func freshEntitlements() -> Entitlements {
        let suite = "StoreKitPurchaseTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return Entitlements(defaults: defaults, arguments: ["-AEUITestFree"])
    }

    @MainActor
    private func makeSession() throws -> SKTestSession {
        let store = try SKTestSession(configurationFileNamed: "AirlineEmpire")
        store.resetToDefaultState()
        store.disableDialogs = true
        store.clearTransactions()
        return store
    }

    @MainActor
    func testRealStoreKitLifetimePurchaseAndRestore() async throws {
        let store = try SKTestSession(configurationFileNamed: "AirlineEmpire")
        store.resetToDefaultState()
        store.disableDialogs = true
        store.clearTransactions()
        defer { store.clearTransactions(); store.resetToDefaultState() }
        let entitlements = freshEntitlements()
        await entitlements.start()
        XCTAssertFalse(entitlements.isPro)
        XCTAssertEqual(entitlements.products.count, ProProduct.allCases.count)
        _ = try XCTUnwrap(entitlements.products[.lifetime], "StoreKit did not load the lifetime product")
        try await buy(.lifetime, with: entitlements)
        XCTAssertTrue(entitlements.isPro)
        XCTAssertEqual(entitlements.lastOutcome, .purchased(.lifetime))
        // A stale offer must close when verified ownership is refreshed,
        // including ownership obtained while the app was suspended.
        entitlements.presentedGate = .direct
        await entitlements.refreshEntitlement()
        XCTAssertNil(entitlements.presentedGate)
        let restored = freshEntitlements()
        await restored.start()
        await restored.restore()
        XCTAssertTrue(restored.isPro)
        XCTAssertEqual(restored.lastOutcome, .restored)
    }

    @MainActor
    func testFailedPurchaseShowsErrorWithoutGrantingPro() async throws {
        let store = try SKTestSession(configurationFileNamed: "AirlineEmpire")
        store.resetToDefaultState()
        store.disableDialogs = true
        store.clearTransactions()
        defer { store.clearTransactions(); store.resetToDefaultState() }
        // `failTransactionsEnabled` is deprecated from iOS 17, the app's
        // floor, so the replacement needs no availability check: a
        // simulated error on the purchase API makes `Product.purchase()`
        // throw, which is the failure `Entitlements` reports. Cleared by
        // `resetToDefaultState()` in the defer above.
        try await store.setSimulatedError(.generic(.unknown), forAPI: .purchase)
        let entitlements = freshEntitlements()
        await entitlements.start()
        _ = try XCTUnwrap(entitlements.products[.lifetime], "StoreKit did not load the lifetime product")
        await entitlements.purchase(.lifetime)
        XCTAssertFalse(entitlements.isPro)
        guard case .failed = entitlements.lastOutcome else { XCTFail("Missing purchase error"); return }
    }

    @MainActor
    func testPendingApprovalDoesNotGrantProEarly() async throws {
        let store = try SKTestSession(configurationFileNamed: "AirlineEmpire")
        store.resetToDefaultState()
        store.disableDialogs = true
        store.clearTransactions()
        store.askToBuyEnabled = true
        defer { store.clearTransactions(); store.resetToDefaultState() }
        let entitlements = freshEntitlements()
        await entitlements.start()
        _ = try XCTUnwrap(entitlements.products[.lifetime], "StoreKit did not load the lifetime product")
        await entitlements.purchase(.lifetime)
        XCTAssertEqual(entitlements.lastOutcome, .pending)
        XCTAssertFalse(entitlements.isPro)
    }

    @MainActor
    func testExpiredSubscriptionReturnsToFree() async throws {
        let store = try SKTestSession(configurationFileNamed: "AirlineEmpire")
        store.resetToDefaultState()
        store.disableDialogs = true
        store.clearTransactions()
        defer { store.clearTransactions(); store.resetToDefaultState() }
        let entitlements = freshEntitlements()
        await entitlements.start()
        let weekly = try XCTUnwrap(entitlements.products[.weekly], "StoreKit did not load the weekly product")
        try await buy(.weekly, with: entitlements)
        XCTAssertTrue(entitlements.isPro)
        try store.expireSubscription(productIdentifier: ProProduct.weekly.rawValue)
        // Wait for Apple's status to say the plan expired. Until it does,
        // `readEntitlement` keeps Pro by assuming the renewal the device has
        // not seen yet (`ProEntitlement.assumingRenewal`): the intended
        // offline behaviour, and why "Pro still on" kept failing this test
        // on loaded runners (main 19f8cc4, #61) however long it polled.
        let group = try XCTUnwrap(weekly.subscription?.subscriptionGroupID)
        var lapseReported = false
        for _ in 0..<300 {
            let states = (try? await Product.SubscriptionInfo.status(for: group))?
                .map(\.state) ?? []
            if states.contains(.expired) { lapseReported = true; break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(lapseReported, "The StoreKit session never reported the plan expired")
        for _ in 0..<50 {
            await entitlements.refreshEntitlement()
            if !entitlements.isPro { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertFalse(entitlements.isPro)

        // Restore must say the subscription ended, not that no purchase was
        // ever found. `.failed` is tolerated only because `AppStore.sync` is
        // not always served by a local StoreKit session.
        await entitlements.restore()
        switch entitlements.lastOutcome {
        case .ended(let tier, _, let refunded)?:
            XCTAssertEqual(tier, .weekly)
            XCTAssertFalse(refunded)
        case .failed?:
            break
        default:
            XCTFail("A lapsed subscriber was told: \(String(describing: entitlements.lastOutcome))")
        }
    }

    /// A launch with no network has no products, and renewal state used to
    /// be read only through a loaded product — so a subscriber in billing
    /// grace lost Pro offline. The state must come from the subscription
    /// group itself. Turning auto-renew off is the observable stand-in:
    /// only the group's status can say the subscription will not renew.
    @MainActor
    func testRenewalStateIsReadWithoutLoadedProducts() async throws {
        let store = try SKTestSession(configurationFileNamed: "AirlineEmpire")
        store.resetToDefaultState()
        store.disableDialogs = true
        store.clearTransactions()
        defer { store.clearTransactions(); store.resetToDefaultState() }
        let buyer = freshEntitlements()
        await buyer.start()
        _ = try XCTUnwrap(buyer.products[.weekly], "StoreKit did not load the weekly product")
        try await buy(.weekly, with: buyer)
        XCTAssertTrue(buyer.isPro)
        let purchase = try XCTUnwrap(store.allTransactions().last {
            $0.productIdentifier == ProProduct.weekly.rawValue
        })
        try store.disableAutoRenewForTransaction(identifier: purchase.identifier)

        // A second owner that never loads products, as at an offline launch.
        let offline = freshEntitlements()
        for _ in 0..<50 {
            await offline.refreshEntitlement()
            if offline.isPro, !offline.entitlement.willRenew { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(offline.products.isEmpty)
        XCTAssertTrue(offline.isPro)
        XCTAssertFalse(offline.entitlement.willRenew,
                       "Renewal state must be read from the subscription group, not a loaded product")
    }

    /// MON-01: refreshes that overlap the purchase — Apple's sheet alone
    /// makes the scene inactive and active again — must not cost the buyer
    /// their confirmation or the conversion record.
    @MainActor
    func testOverlappingRefreshesDoNotLoseThePurchase() async throws {
        let store = try makeSession()
        defer { store.clearTransactions(); store.resetToDefaultState() }
        let entitlements = freshEntitlements()
        await entitlements.start()
        _ = try XCTUnwrap(entitlements.products[.weekly], "StoreKit did not load the weekly product")
        XCTAssertTrue(entitlements.present(.direct))
        async let buy: Void = entitlements.purchase(.weekly)
        async let first: Void = entitlements.refreshEntitlement()
        async let second: Void = entitlements.refreshEntitlement()
        _ = await (buy, first, second)
        XCTAssertEqual(entitlements.lastOutcome, .purchased(.weekly))
        XCTAssertNotNil(entitlements.paywallHistory.lastPresented)
        XCTAssertTrue(entitlements.isPro)
        XCTAssertNil(entitlements.presentedGate)
        XCTAssertFalse(entitlements.isRefreshing)
    }

    /// MON-02: no unprompted offer is made while an entitlement read is in
    /// flight; the same offer is made once it has landed.
    @MainActor
    func testNoUnpromptedOfferWhileOwnershipIsBeingRead() async throws {
        let store = try makeSession()
        defer { store.clearTransactions(); store.resetToDefaultState() }
        let entitlements = freshEntitlements()
        await entitlements.start()
        _ = try XCTUnwrap(entitlements.products[.weekly], "StoreKit did not load the weekly product")
        let refreshing = Task { await entitlements.refreshEntitlement() }
        await Task.yield()
        if entitlements.isRefreshing {
            entitlements.offerOnFirstRunIfDue()
            XCTAssertNil(entitlements.presentedGate)
        }
        await refreshing.value
        XCTAssertFalse(entitlements.isRefreshing)
        entitlements.offerOnFirstRunIfDue()
        XCTAssertEqual(entitlements.presentedGate, .firstFlight)
    }

    /// MON-03 and MON-17: an Ask to Buy approval replaces "awaiting
    /// approval" with the purchase, and closing the sheet while waiting is
    /// not a refusal.
    @MainActor
    func testAskToBuyApprovalReplacesThePendingMessage() async throws {
        let store = try makeSession()
        store.askToBuyEnabled = true
        defer { store.clearTransactions(); store.resetToDefaultState() }
        let entitlements = freshEntitlements()
        await entitlements.start()
        _ = try XCTUnwrap(entitlements.products[.lifetime], "StoreKit did not load the lifetime product")
        entitlements.offerOnFirstRunIfDue()
        XCTAssertEqual(entitlements.presentedGate, .firstFlight)
        await entitlements.purchase(.lifetime)
        XCTAssertEqual(entitlements.lastOutcome, .pending)
        entitlements.presentedGate = nil
        entitlements.paywallDismissed()
        XCTAssertEqual(entitlements.paywallHistory.declineCount, 0,
                       "Waiting for a parent is not a refusal")
        XCTAssertEqual(entitlements.lastOutcome, .pending)

        let pending = try XCTUnwrap(store.allTransactions().last {
            $0.productIdentifier == ProProduct.lifetime.rawValue
        })
        try store.approveAskToBuyTransaction(identifier: pending.identifier)
        for _ in 0..<50 {
            if entitlements.isPro { break }
            try await Task.sleep(for: .milliseconds(100))
            await entitlements.refreshEntitlement()
        }
        XCTAssertTrue(entitlements.isPro)
        XCTAssertEqual(entitlements.lastOutcome, .purchased(.lifetime))
    }

    /// MON-04: Lifetime wins the grant, but a renewing plan beside it is
    /// still reported, so Settings can say it renews and offer to manage it.
    @MainActor
    func testLifetimeOwnerStillSeesTheRenewingSubscription() async throws {
        let store = try makeSession()
        defer { store.clearTransactions(); store.resetToDefaultState() }
        let entitlements = freshEntitlements()
        await entitlements.start()
        _ = try XCTUnwrap(entitlements.products[.weekly], "StoreKit did not load the weekly product")
        try await buy(.weekly, with: entitlements)
        XCTAssertEqual(entitlements.lastOutcome, .purchased(.weekly))
        await entitlements.purchase(.lifetime)
        XCTAssertEqual(entitlements.lastOutcome, .purchased(.lifetime))
        XCTAssertEqual(entitlements.entitlement.grantedBy, .lifetime)
        XCTAssertEqual(entitlements.activeSubscription?.grantedBy, .weekly)
        XCTAssertEqual(entitlements.activeSubscription?.willRenew, true)
    }

    /// MON-05: a renewal in billing retry is a payment problem, not an
    /// ended subscription, and Restore says so.
    @MainActor
    func testBillingRetryIsReportedAsABillingIssue() async throws {
        let store = try makeSession()
        store.shouldEnterBillingRetryOnRenewal = true
        defer { store.clearTransactions(); store.resetToDefaultState() }
        let entitlements = freshEntitlements()
        await entitlements.start()
        _ = try XCTUnwrap(entitlements.products[.weekly], "StoreKit did not load the weekly product")
        try await buy(.weekly, with: entitlements)
        XCTAssertTrue(entitlements.isPro)
        try store.forceRenewalOfSubscription(productIdentifier: ProProduct.weekly.rawValue)
        for _ in 0..<50 {
            await entitlements.refreshEntitlement()
            if entitlements.billingIssue != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(entitlements.billingIssue, .weekly)
        XCTAssertFalse(entitlements.isPro, "Retry without a grace period does not grant access")

        await entitlements.restore()
        switch entitlements.lastOutcome {
        case .billingIssue(let tier)?:
            XCTAssertEqual(tier, .weekly)
        case .failed?:
            break  // `AppStore.sync` is not always served by a local session.
        default:
            XCTFail("A subscriber in billing retry was told: \(String(describing: entitlements.lastOutcome))")
        }
    }

    /// MON-08: a message from an earlier screen does not follow the player
    /// into the paywall; an unapproved purchase does, because it is still
    /// true.
    @MainActor
    func testStaleOutcomeIsClearedWhenThePaywallOpens() {
        let entitlements = freshEntitlements()
        entitlements.lastOutcome = .nothingToRestore
        XCTAssertTrue(entitlements.present(.direct))
        XCTAssertNil(entitlements.lastOutcome)

        entitlements.lastOutcome = .failed("Something went wrong")
        entitlements.paywallDismissed()
        XCTAssertNil(entitlements.lastOutcome)

        entitlements.lastOutcome = .pending
        XCTAssertTrue(entitlements.present(.direct))
        XCTAssertEqual(entitlements.lastOutcome, .pending)
    }
}
