import Foundation
import Observation
import StoreKit
import AirlineEmpireCore

// `StoreKit.Transaction`, spelled out at every use below, is not verbosity.
// Core's ledger has its own `Transaction` (`Domain/Ledger.swift`) — the thing
// that moves money inside the simulation — and this file imports both
// modules, so the bare name is ambiguous and the module refuses to compile.
//
// It is worth knowing how that reached CI: `swiftc -parse` is the only
// compiler check a Linux session has, and it resolves no names, so it passed
// this file cleanly. The macOS build found it in seconds. This is the second
// defect class `docs/APPLE_VALIDATION.md` §5 warns about, met in person.

/// The app's one owner of purchases (docs/MONETIZATION.md §7).
///
/// StoreKit's purchase logic lives here and nowhere else (the other files
/// that import it only present Apple's sheets or report to RevenueCat), for
/// the reason every other Apple
/// framework in this project is fenced off the same way: Core has to build
/// and test on Linux, and the *rules* about what a purchase is worth already
/// live there (`ProEntitlement`, `ContentAccess`). This object's whole job is
/// to turn Apple's transactions into that value type and to hold the
/// products the paywall renders.
///
/// It is deliberately not a singleton. `GameController` is the composition
/// root's other half; both are created once by the scene and injected, which
/// is what lets a UI test run the whole app with `-AEUITestPro` and
/// photograph the late game without a sandbox account.
@MainActor
@Observable
final class Entitlements {

    // MARK: - State the UI reads

    /// What the player currently owns. Starts free and stays free until
    /// StoreKit says otherwise, which is the right way round: a first launch
    /// with no network must open a playable free game, not a spinner.
    private(set) var entitlement: ProEntitlement = .free

    /// The loaded App Store products, by tier. Empty until `load()` returns —
    /// the paywall renders a skeleton rather than inventing prices.
    private(set) var products: [ProProduct: Product] = [:]

    /// Whether this account may still take an introductory offer. One per
    /// subscription group per Apple Account, ever, which is why it is a
    /// single flag rather than one per product.
    private(set) var isEligibleForIntroOffer = false

    /// Why the product load failed, if it did. Surfaced on the paywall so a
    /// player on a plane sees "prices unavailable offline" instead of an
    /// empty sheet with a dead button.
    private(set) var loadFailure: String?

    private(set) var isLoadingProducts = false

    /// A purchase or restore in flight. The buy button must not be tappable
    /// twice — a double purchase is a double charge and a refund request.
    private(set) var isPurchasing = false

    /// The gate the paywall is currently open for, or `nil` if it is closed.
    /// Held here rather than in a view so any screen can raise it and only
    /// `RootView` has to present it.
    var presentedGate: ProGate?

    /// The last purchase outcome worth telling the player about.
    ///
    /// Cleared whenever the paywall opens or closes. One value feeds both
    /// Settings and the paywall's checkout area, so without that a "no
    /// previous purchase" from a Settings restore turned up days later under
    /// the buy button, pushing the plans off a small screen.
    var lastOutcome: Outcome?

    /// The player's own renewing plan, even when Lifetime is what grants
    /// Pro. `entitlement` collapses everything to one grant and Lifetime wins
    /// it, so a Lifetime owner (bought on another device, or shared by Family
    /// Sharing) whose weekly plan still renewed was told "Nothing renews" and
    /// offered no way to cancel a charge that bought nothing.
    private(set) var activeSubscription: ProEntitlement?

    /// A subscription Apple is still trying to bill after any grace period
    /// ended. Not Pro — access is lapsed — but not "ended" either: the fix
    /// is a payment method, not a new subscription.
    private(set) var billingIssue: ProProduct?

    /// The presentation history, persisted across launches.
    private(set) var paywallHistory: PaywallPolicy.History

    /// The access rules in force. Everything in the game asks this, and
    /// nothing in the game asks which product paid for it.
    var access: ContentAccess { entitlement.access() }

    var isPro: Bool { entitlement.isPro() }

    enum Outcome: Equatable {
        case purchased(ProProduct)
        case restored
        case nothingToRestore
        /// Restore found a purchase, but it no longer grants Pro: a
        /// subscription that expired, or a purchase Apple refunded or
        /// revoked. `on` is when access ended.
        case ended(ProProduct, on: Date, refunded: Bool)
        /// Restore found a subscription in billing retry: Apple could not
        /// take the renewal and is still trying.
        case billingIssue(ProProduct)
        case pending
        case failed(String)
    }

    // MARK: - Setup

    private let defaults: UserDefaults
    private var updatesTask: Task<Void, Never>?
    private var expiryTask: Task<Void, Never>?
    private var refreshGeneration = 0

    /// The newest entitlement read, while one is running. Every caller of
    /// `refreshEntitlement()` waits for whatever is newest when it wakes, not
    /// only for the read it started (MON-01).
    private var refreshTask: Task<Void, Never>?

    /// The tier of an Ask to Buy (or payment-needs-action) purchase that has
    /// not been approved yet. Kept apart from `lastOutcome`, which the player
    /// can dismiss and the paywall clears, because the approval arrives on
    /// the transaction listener long after either may have happened.
    private var awaitingApproval: ProProduct?

    /// Tests use the real free/StoreKit path unless they explicitly opt into
    /// `-AEUITestPro` for a gameplay fixture that needs the full world.
    private let testingOverride: ProEntitlement?

    init(defaults: UserDefaults = .standard,
         arguments: [String] = ProcessInfo.processInfo.arguments) {
        self.defaults = defaults
        #if DEBUG
        if arguments.contains("-AEUITestFree") {
            self.testingOverride = .free
        } else if arguments.contains("-AEUITestPro") {
            self.testingOverride = .lifetime
        } else {
            self.testingOverride = nil
        }
        #else
        self.testingOverride = nil
        #endif
        self.paywallHistory = Self.loadHistory(from: defaults)
        if let testingOverride { entitlement = testingOverride }
    }

    // No `deinit` cancelling `updatesTask`. Two reasons, and the first is
    // that it does not compile: this class is `@MainActor`, `deinit` is not,
    // and Swift refuses the reference ("main actor-isolated property
    // 'updatesTask' can not be referenced from a nonisolated context").
    //
    // The second is that it was never needed. The listener captures `self`
    // weakly and returns the moment it is gone, so the task ends with the
    // object either way — and this object is created once by the scene and
    // lives as long as the app.

    /// Whether StoreKit is the source of truth for this process.
    ///
    /// False only for a UI-test run pinned to Pro, which must not have its
    /// pretend entitlement overwritten by an empty `currentEntitlements`. A
    /// run pinned to *free* still talks to StoreKit — against the scheme's
    /// test configuration — so a UI test can drive a real purchase all the
    /// way from the paywall to an unlocked game.
    private var readsStoreKit: Bool { testingOverride?.isPro() != true }

    /// Starts the transaction listener and loads products.
    ///
    /// The listener is started *before* the first entitlement refresh, and
    /// that order matters: a transaction that completes while the app is
    /// launching — an Ask to Buy approval, a purchase made on another device,
    /// an interrupted purchase Apple is retrying — arrives on `updates` and
    /// would be lost in the gap otherwise. A lost transaction is a player who
    /// paid and did not get the game.
    func start() async {
        guard readsStoreKit, updatesTask == nil else { return }
        RevenueCatReporting.configure()
        updatesTask = Task { [weak self] in
            for await update in StoreKit.Transaction.updates {
                guard let self else { return }
                await self.apply(update)
            }
        }
        await refreshEntitlement()
        await loadProducts()
        RevenueCatReporting.sync()
    }

    // MARK: - Products

    func loadProducts() async {
        guard readsStoreKit, !isLoadingProducts else { return }
        isLoadingProducts = true
        defer { isLoadingProducts = false }
        do {
            let loaded = try await Product.products(
                for: ProProduct.allCases.map(\.rawValue))
            var byTier: [ProProduct: Product] = [:]
            for product in loaded {
                if let tier = ProProduct(rawValue: product.id) { byTier[tier] = product }
            }
            products = byTier
            // A partial load is a failure too. One product missing from a
            // storefront (lifetime not cleared for sale, an App Store Connect
            // state) left its card on "Loading price" for ever, and when it
            // was the default plan the buy button stayed dead with no Retry.
            if byTier.isEmpty {
                loadFailure = "Prices are unavailable right now."
            } else if byTier.count < ProProduct.allCases.count {
                loadFailure = "Some plans are unavailable right now."
            } else {
                loadFailure = nil
            }
            await refreshIntroEligibility()
            await refreshEntitlement()
        } catch {
            // Offline is the common case for a game that advertises itself as
            // playable with no network at all, so this is a normal state and
            // not an error the player did anything about.
            loadFailure = "Prices are unavailable right now. "
                + "Check your connection and try again."
        }
    }

    /// Re-asks StoreKit whether the introductory price is still available.
    /// Called each time the paywall opens: eligibility used to be read only
    /// when products loaded, so a player who took the $0.99 week in this
    /// session was offered it again — a price they could no longer get.
    func refreshOfferEligibility() async {
        guard readsStoreKit else { return }
        await refreshIntroEligibility()
    }

    private func refreshIntroEligibility() async {
        // Asked of the weekly plan because it carries the offer, but the
        // answer is a property of the subscription *group*: taking the intro
        // on any plan spends it for all of them.
        guard let subscription = products[.weekly]?.subscription else {
            isEligibleForIntroOffer = false
            return
        }
        isEligibleForIntroOffer = await subscription.isEligibleForIntroOffer
    }

    /// `preferred` if it can be bought, otherwise the first plan that can,
    /// in paywall order. Keeps the paywall's selection on a loaded product
    /// so a missing one cannot leave the buy button dead.
    func buyableSelection(_ preferred: ProProduct) -> ProProduct {
        guard products[preferred] == nil else { return preferred }
        return ProProduct.allCases
            .sorted { $0.displayOrder < $1.displayOrder }
            .first { products[$0] != nil } ?? preferred
    }

    // MARK: - Buying

    func purchase(_ tier: ProProduct) async {
        guard !isPurchasing, let product = products[tier] else { return }
        isPurchasing = true
        lastOutcome = nil
        defer { isPurchasing = false }
        do {
            switch try await product.purchase() {
            case .success(let verification):
                // Success is decided by the verified transaction this
                // purchase returned, not by reading `isPro` afterwards. The
                // read raced every other refresh — Apple's confirmation sheet
                // alone makes the scene inactive and active again — and when
                // one overtook it a buyer got no thanks, and the conversion
                // went unrecorded, while the sheet closed under them. The
                // refresh inside `apply` still runs (and is awaited to the
                // newest read) so the game is unlocked by the time this
                // returns.
                let transaction = await apply(verification)
                if let transaction, Self.grants(transaction, tier) {
                    awaitingApproval = nil
                    lastOutcome = .purchased(tier)
                    recordPaywall(wasPurchase: true)
                    presentedGate = nil
                }
            case .pending:
                // Ask to Buy, or a payment method needing action. The
                // transaction will arrive on `Transaction.updates` if and
                // when it is approved, which is why the listener is not
                // optional.
                awaitingApproval = tier
                lastOutcome = .pending
            case .userCancelled:
                break
            @unknown default:
                break
            }
        } catch {
            lastOutcome = .failed(error.localizedDescription)
        }
    }

    /// Whether a verified transaction is the live grant of `tier`: the
    /// product asked for, not refunded, and — for a subscription — not
    /// already past its period.
    private static func grants(_ transaction: StoreKit.Transaction,
                               _ tier: ProProduct) -> Bool {
        guard transaction.productID == tier.rawValue,
              transaction.revocationDate == nil else { return false }
        return transaction.expirationDate.map { $0 > Date() } ?? true
    }

    /// Restores previous purchases.
    ///
    /// Apple requires this button on any app selling non-consumables, and
    /// `Transaction.currentEntitlements` is usually enough on its own —
    /// `AppStore.sync()` prompts for a password, so it runs first only
    /// because a player who tapped Restore has told us the quiet path already
    /// failed them.
    func restore() async {
        guard !isPurchasing else { return }
        isPurchasing = true
        lastOutcome = nil
        defer { isPurchasing = false }
        var failure: Error?
        var cancelled = false
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            // The player dismissed Apple's sign-in. Nothing failed, and an
            // error message for their own tap would read as a broken store.
            cancelled = true
        } catch {
            failure = error
        }
        // Re-read ownership whatever the sync did: `currentEntitlements` can
        // already hold the purchase when the sync prompt fails or is
        // dismissed, and returning early left such a player told "could not
        // be restored" while owning Pro.
        await refreshEntitlement()
        if isPro {
            lastOutcome = .restored
            presentedGate = nil
        } else if let failure {
            lastOutcome = .failed("Purchases could not be restored. " + failure.localizedDescription)
        } else if !cancelled {
            lastOutcome = await endedPurchase() ?? .nothingToRestore
        }
        if failure == nil && !cancelled { RevenueCatReporting.sync(force: true) }
    }

    /// The most recent Pro purchase that no longer grants access, if any.
    ///
    /// `currentEntitlements` has already said nothing is owned; this asks
    /// what *was*. A lapsed subscriber who tapped Restore used to be told no
    /// purchase had ever been found for their Apple Account — which reads as
    /// a lost purchase and sends them hunting for a different account. The
    /// latest transaction per product is enough to say when access ended.
    private func endedPurchase() async -> Outcome? {
        // A renewal Apple is still retrying has not ended, and "subscribe
        // again" does not fix it: a second purchase in the same group goes
        // nowhere useful. `restore()` has just refreshed, so the group's
        // status read there is current.
        if let billingIssue { return .billingIssue(billingIssue) }
        var latest: (tier: ProProduct, date: Date, refunded: Bool)?
        for tier in ProProduct.allCases {
            // An upgraded plan was replaced, not lost; the plan it became
            // carries the date that matters.
            guard let result = await StoreKit.Transaction.latest(for: tier.rawValue),
                  case .verified(let transaction) = result,
                  !transaction.isUpgraded,
                  let recorded = transaction.revocationDate ?? transaction.expirationDate
            else { continue }
            // `currentEntitlements` has already said this grants nothing, so
            // it has ended whatever its date reads. An expiry stamped a few
            // milliseconds ahead of this device's clock (a lapse StoreKit
            // reports by status, or a clock that differs from Apple's) used
            // to fail an `ended <= now` check, and a lapsed subscriber was
            // told there was nothing to restore (StoreKitPurchaseTests, #61).
            let ended = min(recorded, Date())
            if latest.map({ ended > $0.date }) ?? true {
                latest = (tier: tier, date: ended,
                          refunded: transaction.revocationDate != nil)
            }
        }
        return latest.map { Outcome.ended($0.tier, on: $0.date, refunded: $0.refunded) }
    }

    // MARK: - Entitlement

    /// Finishes and reports a transaction, then re-reads ownership.
    ///
    /// Returns the transaction when it verified, so a purchase can judge its
    /// own result from what Apple signed rather than from shared state.
    @discardableResult
    private func apply(_ result: VerificationResult<StoreKit.Transaction>) async
        -> StoreKit.Transaction? {
        guard case .verified(let transaction) = result else {
            lastOutcome = .failed("Apple could not verify this purchase. Try Restore purchases or contact support.")
            return nil
        }
        RevenueCatReporting.record(result)
        await transaction.finish()
        await refreshEntitlement()
        return transaction
    }

    /// Whether an entitlement read is running. The app's own offers wait for
    /// it: a subscriber whose renewal is landing must not be judged on the
    /// expired period (MON-02).
    var isRefreshing: Bool { refreshTask != nil }

    /// Rebuilds the entitlement from what Apple currently says is owned.
    ///
    /// Overlapping calls are coalesced. Every call starts a fresh read — the
    /// caller may know something changed, so an older read is not good
    /// enough — and then waits until the *newest* read has landed, however
    /// many started meanwhile. The previous version had a superseded read
    /// return early without assigning anything, so its caller went on with
    /// the stale entitlement: a buyer was not thanked, and a subscriber whose
    /// renewal arrived on foreground was nudged with the paywall.
    func refreshEntitlement() async {
        guard readsStoreKit else { return }
        refreshGeneration += 1
        let generation = refreshGeneration
        refreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.readEntitlement(generation: generation)
            // Only the newest read clears the slot; an older one finishing
            // late must not make a running read look idle.
            if generation == self.refreshGeneration { self.refreshTask = nil }
        }
        while let newest = refreshTask {
            await newest.value
        }
    }

    /// One read of Apple's ownership. Assigns only if no newer read started
    /// while it ran (`generation`), so results land in the order reads began.
    ///
    /// `currentEntitlements` is the whole truth on purpose: it already
    /// excludes expired subscriptions, refunded purchases and revoked family
    /// sharing, so this method never has to decide those. What it adds is the
    /// facts the *UI* needs and the transaction does not carry — whether a
    /// renewal is being retried, and whether it will renew at all.
    private func readEntitlement(generation: Int) async {
        var candidates: [UInt64: ProEntitlement] = [:]
        var subscriptionGroups = Set<String>()
        // The group seen last time, so its status is asked for even when
        // `currentEntitlements` has nothing in date and no product loaded —
        // which is exactly the offline renewal this has to recognise.
        if let known = defaults.string(forKey: Key.subscriptionGroup) {
            subscriptionGroups.insert(known)
        }
        for await result in StoreKit.Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            if let group = transaction.subscriptionGroupID { subscriptionGroups.insert(group) }
            guard transaction.revocationDate == nil, !transaction.isUpgraded,
                  let tier = ProProduct(rawValue: transaction.productID) else { continue }
            candidates[transaction.originalID] = ProEntitlement(grantedBy: tier,
                                                expiresAt: transaction.expirationDate)
        }
        if let group = (products[.weekly]?.subscription
                        ?? products[.yearly]?.subscription)?.subscriptionGroupID {
            subscriptionGroups.insert(group)
        }
        // All subscription plans share a group. Verify both signed values,
        // and use the grace deadline rather than treating retry as ownership.
        //
        // The group is asked for by ID, not through a loaded `Product`. The
        // grace deadline used to be read only from `products`, which is
        // empty until the App Store answers — so a subscriber whose renewal
        // was being retried and who opened the game offline had a
        // transaction that had already expired, no grace date to extend it,
        // and lost Pro until they found a signal. `currentEntitlements` still
        // carries a grace-period transaction, and its group ID is enough to
        // ask StoreKit's on-device status for the deadline.
        var verifiedSubscriptions: [ProEntitlement] = []
        var lapseConfirmed = false
        var retrying: ProProduct?
        for group in subscriptionGroups.sorted() {
            guard let statuses = try? await Product.SubscriptionInfo.status(for: group)
            else { continue }
            for status in statuses {
                guard case .verified(let transaction) = status.transaction,
                      case .verified(let renewal) = status.renewalInfo,
                      let tier = ProProduct(rawValue: transaction.productID), tier.isSubscription
                else { continue }
                // Apple saying the plan lapsed — expired, refunded, or a
                // renewal it could not take — rules out assuming a renewal
                // the device has not seen (`ProEntitlement.assumingRenewal`).
                let state = status.state
                if state == .expired || state == .revoked || state == .inBillingRetryPeriod {
                    lapseConfirmed = true
                }
                if state == .inBillingRetryPeriod, transaction.revocationDate == nil {
                    retrying = tier
                }
                guard transaction.revocationDate == nil, !transaction.isUpgraded else { continue }
                // A family-shared status must not erase a separate active
                // purchase of the same product. Match the transaction chain.
                candidates[transaction.originalID] = nil
                guard state == .subscribed || state == .inGracePeriod else { continue }
                let verified = ProEntitlement(
                    grantedBy: tier, expiresAt: transaction.expirationDate,
                    isInBillingRetry: state == .inGracePeriod,
                    willRenew: renewal.willAutoRenew,
                    gracePeriodExpiresAt: state == .inGracePeriod
                        ? renewal.gracePeriodExpirationDate : nil)
                candidates[transaction.originalID] = verified
                verifiedSubscriptions.append(verified)
            }
        }
        guard generation == refreshGeneration else { return }

        // Remember the group, for the next read that has nothing else to go
        // on. One group exists; the newest seen is kept if that ever changes.
        if let group = subscriptionGroups.sorted().last,
           defaults.string(forKey: Key.subscriptionGroup) != group {
            defaults.set(group, forKey: Key.subscriptionGroup)
        }

        let now = Date()
        let active = candidates.keys.sorted().compactMap { candidates[$0] }
            .filter { $0.isPro(asOf: now) }
        let bestSubscription = active.filter { $0.grantedBy?.isSubscription == true }
            .max { accessDeadline($0) < accessDeadline($1) }
        var resolved = active.first { $0.grantedBy == .lifetime } ?? bestSubscription

        // The cache holds only what Apple's status verified, renewal flag
        // included; a bare `currentEntitlements` read defaults `willRenew` to
        // true and must not teach the cache a renewal nobody confirmed.
        if let verified = verifiedSubscriptions.filter({ $0.isPro(asOf: now) })
            .max(by: { accessDeadline($0) < accessDeadline($1) }) {
            Self.saveCachedSubscription(verified, to: defaults)
        } else if lapseConfirmed {
            Self.saveCachedSubscription(nil, to: defaults)
        } else if resolved == nil {
            resolved = ProEntitlement.assumingRenewal(
                of: Self.loadCachedSubscription(from: defaults), asOf: now)
        }

        entitlement = resolved ?? .free
        activeSubscription = bestSubscription
            ?? (entitlement.unconfirmedRenewalUntil != nil ? entitlement : nil)
        billingIssue = retrying
        if isPro {
            presentedGate = nil
            // An Ask to Buy approval lands here, through the listener, long
            // after `purchase()` returned `.pending`. Said in the same step
            // that unlocks the game, so the thanks and the unlock arrive
            // together and "awaiting approval" never sits beside an active
            // Pro status (MON-03).
            if let awaited = awaitingApproval, entitlement.grantedBy == awaited {
                awaitingApproval = nil
                lastOutcome = .purchased(awaited)
            }
        }
        scheduleExpiryRefresh()
    }

    private func accessDeadline(_ value: ProEntitlement) -> Date {
        [value.expiresAt, value.gracePeriodExpiresAt, value.unconfirmedRenewalUntil]
            .compactMap { $0 }.max() ?? .distantPast
    }

    private func scheduleExpiryRefresh() {
        expiryTask?.cancel()
        // A Lifetime owner's own subscription is watched too, so the
        // Settings line about it does not outlive it.
        let watched = entitlement.grantedBy?.isSubscription == true
            ? entitlement : activeSubscription
        guard let watched else { return }
        let seconds = max(0.1, accessDeadline(watched).timeIntervalSinceNow + 0.1)
        expiryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) }
            catch { return }
            await self?.refreshEntitlement()
        }
    }

    // MARK: - Paywall presentation

    /// Raises the paywall for `gate`, if the policy allows it.
    ///
    /// Returns whether it was raised, so a caller that was about to perform a
    /// gated action knows whether it has been handled.
    @discardableResult
    func present(_ gate: ProGate) -> Bool {
        guard PaywallPolicy.allowsPresentation(gate: gate, access: access,
                                               history: paywallHistory) else {
            return false
        }
        clearStaleOutcome()
        presentationIsUnprompted = false
        presentedGate = gate
        return true
    }

    /// Drops a message that belongs to an earlier screen (MON-08). An
    /// unapproved purchase is kept: "awaiting approval" is still true, and it
    /// is what stops a child buying the same thing twice.
    private func clearStaleOutcome() {
        if lastOutcome != .pending { lastOutcome = nil }
    }

    /// Whether the open paywall is the app's own offer (first run, nudge)
    /// rather than one the player asked for. Only the app's offers spend the
    /// once-only first-run offer and the nudge budget (`PaywallPolicy.record`).
    private var presentationIsUnprompted = false

    /// Whether an unprompted offer could show real prices right now.
    ///
    /// The app's own offers are one-time or rationed. Spending one on a sheet
    /// that can only say "prices are unavailable" — a player on a plane
    /// landing their first flight — would burn it on the one screen that
    /// cannot sell anything. A player who asks still gets the sheet at once.
    ///
    /// Nor is one made while an entitlement read is running. The scene
    /// awaits its refresh before offering, but a renewal arriving on the
    /// transaction listener can start another; judging a subscriber by the
    /// period that just ended opened the paywall over a paying customer
    /// (MON-02). The offer comes on the next return instead.
    private var canMakeUnpromptedOffer: Bool {
        presentedGate == nil && !products.isEmpty && !isRefreshing
    }

    /// The once-only offer made after the first completed flight.
    func offerOnFirstRunIfDue() {
        guard canMakeUnpromptedOffer,
              PaywallPolicy.shouldOfferOnFirstRun(access: access,
                                                  history: paywallHistory) else { return }
        clearStaleOutcome()
        presentationIsUnprompted = true
        presentedGate = .firstFlight
    }

    /// The periodic, unprompted nudge — the only way the app raises the
    /// paywall on its own after the first run.
    ///
    /// Called when the app returns to the foreground rather than on a timer
    /// inside a session: a sheet that interrupts someone mid-decision is
    /// worse than one that greets them on the way in, and coming back to the
    /// game is the moment a player is between things anyway. Bounded twice
    /// over by the policy — never sooner than a billing period, and never at
    /// all after four refusals.
    func nudgeIfDue() {
        guard canMakeUnpromptedOffer else { return }
        guard PaywallPolicy.shouldNudge(access: access,
                                        history: paywallHistory) else { return }
        clearStaleOutcome()
        presentationIsUnprompted = true
        presentedGate = .direct
    }

    /// Called whenever the sheet closes, however it closed.
    ///
    /// A purchase dismisses the sheet by clearing `presentedGate`, so this
    /// runs for a buyer too — and counting that as a refusal would be wrong
    /// twice over: it is the opposite of what happened, and if the player
    /// later lapses they would resume with a spent nudge budget they never
    /// used. `purchase()` has already recorded the conversion by then, so the
    /// only thing left to do here is nothing.
    ///
    /// The same goes for a purchase waiting on Ask to Buy: the player said
    /// yes and is waiting on a parent, and closing the sheet then used to
    /// spend one of the four refusals (MON-17).
    func paywallDismissed() {
        clearStaleOutcome()
        guard !isPro, awaitingApproval == nil else { return }
        recordPaywall(wasPurchase: false)
    }

    private func recordPaywall(wasPurchase: Bool) {
        paywallHistory = PaywallPolicy.record(paywallHistory,
                                              wasPurchase: wasPurchase,
                                              wasUnprompted: presentationIsUnprompted)
        presentationIsUnprompted = false
        Self.save(paywallHistory, to: defaults)
    }

    // MARK: - Prices, as strings the paywall can render

    /// The renewal price, localised by StoreKit. Never assembled from a
    /// number in this repository: a hard-coded "$8.99" is wrong in every
    /// storefront that is not the United States, and Apple rejects paywalls
    /// whose displayed price disagrees with the product.
    func displayPrice(_ tier: ProProduct) -> String? {
        products[tier]?.displayPrice
    }

    /// The billing period's name for the price line: "week", "year", or
    /// "3 months" for a plan longer than one unit. Core's wording, so a
    /// quarterly plan added in App Store Connect is not sold "per month".
    func periodName(_ tier: ProProduct) -> String {
        guard let period = products[tier]?.subscription?.subscriptionPeriod else {
            return ""
        }
        let unit: PaywallContent.IntroductoryOffer.Unit
        switch period.unit {
        case .day: unit = .day
        case .week: unit = .week
        case .month: unit = .month
        case .year: unit = .year
        @unknown default: return ""
        }
        return PaywallContent.periodName(value: period.value, unit: unit)
    }

    /// The introductory offer, if this account may still take one, in the
    /// shape Core phrases: price, payment mode, period and period count.
    ///
    /// All four are read from the offer Apple will actually apply, so the
    /// paywall's sentence follows App Store Connect rather than the offer
    /// this build happened to ship beside. A payment mode this build does
    /// not know is shown as no offer at all: the renewal price stated alone
    /// is incomplete, but a sentence describing a different charge is false.
    func introductoryOffer(_ tier: ProProduct) -> PaywallContent.IntroductoryOffer? {
        guard isEligibleForIntroOffer,
              let offer = products[tier]?.subscription?.introductoryOffer else {
            return nil
        }
        // `PaymentMode` is a struct of static values rather than an enum,
        // so it is compared rather than switched over.
        let mode: PaywallContent.IntroductoryOffer.PaymentMode
        if offer.paymentMode == .freeTrial {
            mode = .freeTrial
        } else if offer.paymentMode == .payAsYouGo {
            mode = .payAsYouGo
        } else if offer.paymentMode == .payUpFront {
            mode = .payUpFront
        } else {
            return nil
        }
        let unit: PaywallContent.IntroductoryOffer.Unit
        switch offer.period.unit {
        case .day: unit = .day
        case .week: unit = .week
        case .month: unit = .month
        case .year: unit = .year
        @unknown default: return nil
        }
        return PaywallContent.IntroductoryOffer(
            price: offer.displayPrice, paymentMode: mode,
            periodValue: offer.period.value, periodUnit: unit,
            periodCount: offer.periodCount)
    }

    /// The offer as the plan card's one-line summary, e.g. "$0.99 for your
    /// first week". The same clause the commitment line uses, so the card
    /// and the sentence above the button cannot disagree.
    func introductoryTerms(_ tier: ProProduct) -> String? {
        introductoryOffer(tier).map(PaywallContent.introductoryTerms)
    }

    /// The sentence stating what will be charged, and when. Core owns the
    /// wording; this only supplies the localised numbers.
    func commitmentLine(_ tier: ProProduct) -> String? {
        guard let price = displayPrice(tier) else { return nil }
        guard tier.isSubscription else {
            return PaywallContent.lifetimeCommitment(price: price)
        }
        return PaywallContent.commitment(introductory: introductoryOffer(tier),
                                         standard: price,
                                         period: periodName(tier))
    }

    /// The buy button's title.
    func callToAction(_ tier: ProProduct) -> String {
        guard let price = displayPrice(tier) else { return "Unlock Pro" }
        return PaywallContent.callToAction(
            introductory: tier.isSubscription ? introductoryOffer(tier) : nil,
            standard: price, period: periodName(tier),
            isSubscription: tier.isSubscription)
    }

    /// The renewal terms for the offers actually on sale. Apple's free-trial
    /// forfeiture clause is added when any plan this account can take
    /// carries a free trial.
    var subscriptionTerms: String {
        for tier in ProProduct.allCases {
            if let offer = introductoryOffer(tier), offer.paymentMode == .freeTrial {
                return PaywallContent.subscriptionTerms(introductory: offer)
            }
        }
        return PaywallContent.subscriptionTerms
    }

    /// The badge on a plan card, or `nil` for no badge.
    ///
    /// Only two of the three ever carry one, and they carry *different* ones.
    /// Both the yearly and the lifetime beat a year of weekly billing by
    /// around ninety percent, so giving both a gold "SAVE n%" pill would put
    /// two near-identical claims side by side — which reads as decoration and
    /// sells neither. The yearly gets the number, because a subscription is
    /// the thing a percentage is a fair comparison for; the lifetime gets the
    /// verdict.
    func badge(_ tier: ProProduct) -> String? {
        switch tier {
        case .weekly: return nil
        case .lifetime: return products[.lifetime] == nil ? nil : "BEST VALUE"
        case .yearly:
            guard let percent = savingsVersusWeekly(.yearly) else { return nil }
            return "SAVE \(percent)%"
        }
    }

    /// What a tier saves against paying weekly for the same year, as a whole
    /// percent.
    ///
    /// Computed from the loaded products rather than written down, so it
    /// cannot drift from the prices and cannot be wrong in a storefront where
    /// the two tiers are priced differently relative to each other. Returns
    /// `nil` when it would be nothing to boast about, because a "SAVE 2%"
    /// badge is worse than no badge.
    func savingsVersusWeekly(_ tier: ProProduct) -> Int? {
        guard tier != .weekly,
              let weekly = products[.weekly]?.price,
              let price = products[tier]?.price, weekly > 0 else { return nil }
        // A year of weekly billing is 52 renewals. Lifetime is compared
        // against the same year: claiming it against an infinite horizon
        // would be an unfalsifiable number, which is not a claim worth
        // putting on a card.
        let yearOfWeekly = weekly * 52
        guard yearOfWeekly > price else { return nil }
        // Through `Double` for the rounding only: `Decimal` has no
        // `rounded()`, and the result is a badge, not a ledger entry.
        let fraction = (yearOfWeekly - price) / yearOfWeekly
        let percent = Int((NSDecimalNumber(decimal: fraction).doubleValue * 100)
            .rounded())
        return percent >= 20 ? percent : nil
    }

    /// The small print under a plan's price. Honest anchoring: the
    /// comparison is stated in full, never implied by a bigger number.
    func footnote(_ tier: ProProduct) -> String? {
        switch tier {
        case .weekly:
            return nil
        case .yearly:
            guard let product = products[.yearly] else { return nil }
            return product.priceFormatStyle.format(product.price / 52)
                + " per week, billed yearly"
        case .lifetime:
            // The comparison that actually sells this tier, said as a
            // duration rather than as a second percentage: how long the
            // weekly plan takes to cost the same. Rounded down, so the claim
            // is conservative rather than flattering.
            guard let weekly = products[.weekly]?.price,
                  let lifetime = products[.lifetime]?.price, weekly > 0 else {
                return nil
            }
            let weeks = Int((NSDecimalNumber(decimal: lifetime / weekly)
                .doubleValue).rounded(.down))
            guard weeks >= 2 else { return nil }
            return "The price of about \(weeks) weeks of Pro Weekly — yours for good"
        }
    }

    // MARK: - History persistence

    private enum Key {
        static let history = "ae.paywallHistory"
        /// The last subscription Apple's status verified (MON-06).
        static let cachedSubscription = "ae.cachedSubscription"
        /// The subscription group seen last, asked for at every read.
        static let subscriptionGroup = "ae.subscriptionGroup"
    }

    private static func loadCachedSubscription(from defaults: UserDefaults) -> ProEntitlement? {
        guard let data = defaults.data(forKey: Key.cachedSubscription) else { return nil }
        return try? JSONDecoder().decode(ProEntitlement.self, from: data)
    }

    private static func saveCachedSubscription(_ value: ProEntitlement?,
                                               to defaults: UserDefaults) {
        guard let value, let data = try? JSONEncoder().encode(value) else {
            defaults.removeObject(forKey: Key.cachedSubscription)
            return
        }
        defaults.set(data, forKey: Key.cachedSubscription)
    }

    private static func loadHistory(from defaults: UserDefaults) -> PaywallPolicy.History {
        guard let data = defaults.data(forKey: Key.history),
              let decoded = try? JSONDecoder().decode(PaywallPolicy.History.self,
                                                      from: data) else {
            return PaywallPolicy.History()
        }
        return decoded
    }

    private static func save(_ history: PaywallPolicy.History,
                             to defaults: UserDefaults) {
        guard let data = try? JSONEncoder().encode(history) else { return }
        defaults.set(data, forKey: Key.history)
    }
}
