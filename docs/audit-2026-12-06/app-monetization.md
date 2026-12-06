# Audit: app-monetization

## Summary
Most of the 18 Oct audit's monetization items are already fixed in current code: the offline grace path reads the group from `currentEntitlements`, restore reports lapsed and refunded purchases, the intro sentence follows the real offer, Manage subscription uses `manageSubscriptionsSheet`, and the privacy policy covers Game Center. The privacy manifest matches RevenueCat's guidance for anonymous IDs.
What is left is mostly state bugs: entitlement refreshes can overtake each other, so a buyer's success is not recorded, a paying subscriber can see a nudge, and a stale "awaiting approval" message stays up. There is also wrong or missing UI when a lifetime owner also has an active subscription or a renewal is in billing retry.
No P0 found. 0 × P0, 4 × P1, 5 × P2, 9 × P3.

Paths: `App/` = `AirlineEmpireApp/Sources/`, `Core/` = `AirlineEmpireCore/Sources/AirlineEmpireCore/`.

---

### MON-01 · P1 · A later refresh overtakes an earlier one, so the purchase outcome and conversion record can be lost
- **Where:** `AirlineEmpireApp/Sources/Monetization/Entitlements.swift:321-324,371` (generation guard), `:214-221` (purchase reads `isPro` right after `apply`), `AirlineEmpireApp/Sources/App/AirlineEmpireApp.swift:115-131`
- **What:** `refreshEntitlement()` returns early, without assigning, when a newer call has started (`guard generation == refreshGeneration else { return }`). Callers that `await` it then read a stale `entitlement`. `purchase()` decides success from `isPro` right after `apply(verification)`. If another refresh starts during that window, `isPro` is still false. Then `lastOutcome = .purchased` is never set: no "Welcome to Pro" banner (the `onChange(of: lastOutcome)` in `PaywallView.swift:307`) and no inline feedback. `recordPaywall(wasPurchase: true)` is skipped too. The newer refresh closes the sheet a moment later with no explanation. The other refresh can come from the scene-phase task (`AirlineEmpireApp.swift:123`), from `loadProducts()` (`:176`), from the `Transaction.updates` listener, or from the expiry task.
- **Trigger:** Apple's purchase confirmation sheet makes the scene inactive and then active, which starts `.task(id: scenePhase)` → `refreshEntitlement()` at about the same moment `product.purchase()` returns. That makes the race likely on real devices (Medium: depends on the order of those two events).
- **Fix:** Coalesce refreshes. Keep `private var refreshTask: Task<Void, Never>?`. A new call cancels or replaces it, and every caller awaits the *latest* task (loop `while let t = refreshTask { await t.value; if t == refreshTask { break } }`), so no caller returns before the entitlement reflects the newest read. Also, in `purchase()`, take `.purchased(tier)` from the verified transaction itself (`transaction.productID == tier.rawValue && transaction.revocationDate == nil`), not from `isPro`.
- **Test:** `AirlineEmpireApp/Tests/StoreKitPurchaseTests.swift`: start a purchase of `.weekly` and, concurrently, call `refreshEntitlement()` twice (`async let`). Assert `lastOutcome == .purchased(.weekly)` and `paywallHistory.lastPresented != nil`.
- **Confidence:** High for the code path. Medium for how often it happens on devices.

### MON-02 · P1 · A paying subscriber can get the unprompted nudge at renewal time
- **Where:** `AirlineEmpireApp/Sources/App/AirlineEmpireApp.swift:123-131`, `AirlineEmpireApp/Sources/Monetization/Entitlements.swift:73-75,444-450`
- **What:** `access`/`isPro` are computed against `Date()`. A weekly subscriber whose `expiresAt` passed while the app was in the background is "free" until a refresh lands. On return, the scene task awaits `refreshEntitlement()`. If the renewal arrives on `Transaction.updates` at the same moment (the normal case on foreground), `apply` starts a newer refresh. The scene task's refresh then returns early (MON-01), and `nudgeIfDue()` runs against the expired entitlement. `products` is loaded, `presentedGate == nil`, and for most subscribers `lastPresented` is more than 7 days old. So the paywall opens over a paying customer, and the game pauses under it. It closes when the newer refresh finishes. This breaks the stated rule "A Pro player is never shown a paywall" (`docs/MONETIZATION.md` §6).
- **Fix:** Same coalescing as MON-01. In addition, `nudgeIfDue()` and `offerOnFirstRunIfDue()` should first `await` the in-flight refresh (make them `async`), or bail out if `refreshTask != nil`.
- **Test:** App XCTest: put an `Entitlements` with an expired weekly fixture into an `SKTestSession`, call `expireSubscription` then auto-renew, and run the scene sequence (`refreshEntitlement` racing an update). Assert `presentedGate == nil`.
- **Confidence:** Medium.

### MON-03 · P1 · "Awaiting approval" stays up after Ask to Buy is approved
- **Where:** `AirlineEmpireApp/Sources/Monetization/Entitlements.swift:148-153,304-312`, `AirlineEmpireApp/Sources/Monetization/PurchaseFeedback.swift:33-34`, `AirlineEmpireApp/Sources/Monetization/PaywallView.swift:323-328`
- **What:** When the approved transaction arrives through `Transaction.updates`, `apply()` refreshes the entitlement but never touches `lastOutcome`. It stays `.pending`. Settings → Pro then shows the active-Pro status row *and* "Your purchase is awaiting approval or payment confirmation…" until the player taps Dismiss. The celebration in `PaywallPresentation` reads `.pending` but does not clear it.
- **Fix:** In the `updates` loop (or at the end of `apply`), `if lastOutcome == .pending && isPro { lastOutcome = .purchased(tier) }`. Alternatively, clear it in the `onChange(of: isPro)` handler after celebrating. Prefer `Entitlements` so the logic stays in one place.
- **Test:** Extend `testPendingApprovalDoesNotGrantProEarly`: `try store.approveAskToBuyTransaction(identifier:)`, wait for `isPro`, then assert `lastOutcome != .pending`.
- **Confidence:** High.

### MON-04 · P1 · A lifetime owner with an active subscription is told "Nothing renews", and Manage subscription is hidden
- **Where:** `AirlineEmpireApp/Sources/Monetization/Entitlements.swift:372-374`, `AirlineEmpireApp/Sources/Monetization/ProLock.swift:151-163,199-203`, `AirlineEmpireApp/Resources/AirlineEmpire.storekit` (`familyShareable: true` on all three)
- **What:** `refreshEntitlement` collapses everything to one `ProEntitlement`, and lifetime wins. `ProSection` shows "Yours permanently. Nothing renews." and only offers Manage subscription when `grantedBy?.isSubscription`. A player who owns or receives Lifetime (Family Sharing is enabled; or they bought it on another device) while their own weekly plan still renews is told nothing renews. They also get no in-app path to cancel a $8.99/week charge that buys nothing. That leads to refund requests and 1-star reviews.
- **Fix:** In `Entitlements`, also publish `activeSubscription: ProEntitlement?` (the best subscription candidate, kept even when lifetime wins). In `ProSection`, show Manage subscription whenever `activeSubscription != nil`. When lifetime and a renewing subscription coexist, add the line "You also have Pro Weekly renewing <date> — you don't need it with Lifetime."
- **Test:** `StoreKitPurchaseTests`: buy `.weekly`, then `.lifetime`. Assert `entitlements.activeSubscription?.grantedBy == .weekly` and `willRenew == true`.
- **Confidence:** High (logic). Medium on how often it happens.

### MON-05 · P2 · A subscriber in billing retry who taps Restore is told the subscription "ended" and to "subscribe again"
- **Where:** `AirlineEmpireApp/Sources/Monetization/Entitlements.swift:284-299`, `AirlineEmpireApp/Sources/Monetization/PurchaseFeedback.swift:42-49`, `AirlineEmpireApp/Sources/Monetization/ProLock.swift:151`
- **What:** After grace ends (or with no grace configured), the status is `.inBillingRetryPeriod`. `endedPurchase()` sees `expirationDate <= now` and reports `.ended(…, refunded: false)`: "subscription ended on X … You can subscribe again at any time." In fact Apple is still retrying the charge, and the fix is to update the payment method. Trying to "subscribe again" in the same group does not work well. Manage subscription is also hidden, because `entitlement` is `.free`.
- **Fix:** In `endedPurchase()`, read `Product.SubscriptionInfo.status(for: group)` and, if `state == .inBillingRetryPeriod`, return a new `Outcome.billingIssue(tier)`. The message should be "Apple couldn't renew Pro Weekly. Update your payment method to restore access." with a button that opens `manageSubscriptionsSheet`. Show Manage subscription in `ProSection` for this state too.
- **Test:** `StoreKitPurchaseTests`: `store.billingIssuesEnabled = true` (or `enableBillingRetry`), buy weekly, force a failed renewal, run `restore()`, then assert `.billingIssue`.
- **Confidence:** Medium-High.

### MON-06 · P2 · A weekly renewal that happens while offline locks the game until the device is back online
- **Where:** `AirlineEmpireApp/Sources/Monetization/Entitlements.swift:325-338,62-67` (Core `ProEntitlement.isPro`)
- **What:** The game advertises full offline play (`store/metadata/review/notes.txt`, `site/support.html`). For a renewing weekly subscriber whose renewal date passes while the device is offline, `currentEntitlements` holds only the expired transaction, so it is filtered out. `products` is empty offline, so `subscriptionGroups` is empty (the fallback at `:335-338` needs loaded products) and no status is read. The result is `.free`: the era ceiling drops back to Regional mid-campaign every week the player is offline (on a plane, for example) at renewal time. The grace-period fix only covers transactions that still appear in `currentEntitlements`.
- **Fix:** Persist the last verified subscription group ID and the last good entitlement (with `willRenew`) in `defaults`. When the refresh found no network evidence (status lookup failed or no group was known) *and* the cached entitlement had `willRenew == true`, honour it for a bounded offline tolerance (for example `expiresAt + 3 days`). Always use the persisted group ID in the status loop.
- **Test:** App XCTest with an injected status provider, or a Core-level pure function `ProEntitlement.offlineTolerant(cached:now:)` in `AirlineEmpireCore/Tests/AirlineEmpireCoreTests/MonetizationTests.swift` that checks the bound.
- **Confidence:** Medium (StoreKit's offline `status` caching is not documented; to confirm on a device in airplane mode).

### MON-07 · P2 · The buy button names the intro price, not the billed amount (guideline 3.1.2 risk)
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Monetization/PaywallContent.swift:280-287`, `AirlineEmpireApp/Sources/Monetization/PaywallView.swift:187-205`
- **What:** With the live $0.99 pay-as-you-go offer, the most conspicuous element on the paywall is the primary button "Start for $0.99". The recurring $8.99/week appears at body size in the commitment line, and at metric size on the plan card, which may have scrolled off. App Review's 3.1.2(c) wording is "promotes the introductory period more clearly and conspicuously than the billed amount". The file's own doc comment cites this as the rejection to avoid. It passed review once, but any resubmission can be read differently.
- **Fix:** CTA for a subscription with an offer: `"Subscribe — \(introductory terms short), then \(standard)/\(period)"` would be too long. Use the neutral `"Subscribe"` / `"Start Pro Weekly"`, keep the price sentence directly above, or put both amounts in the button. Update `theCallToActionAlwaysNamesAPrice`.
- **Test:** Core: `callToAction(introductory: launchOffer, …)` must contain the standard price, or no price at all, but never the intro price alone.
- **Confidence:** Medium (it is a review-judgement risk, not a bug).

### MON-08 · P2 · A stale `lastOutcome` appears on the wrong screen
- **Where:** `AirlineEmpireApp/Sources/Monetization/Entitlements.swift:66`, `AirlineEmpireApp/Sources/Monetization/PurchaseFeedback.swift:9`, `PaywallView.swift:120`, `ProLock.swift:165`
- **What:** One `lastOutcome` feeds both Settings and the paywall's fixed checkout area. A "No previous purchase was found…" from a Settings restore shows up days later, under the buy button, the next time the paywall opens. It is several lines plus a Dismiss button in the non-scrolling `safeAreaInset`, which pushes the plans out of view on small phones. A purchase failure shown in the paywall also reappears in Settings.
- **Fix:** Set `lastOutcome = nil` in `present(_:)`, `offerOnFirstRunIfDue()` and `nudgeIfDue()` (where `presentedGate` is set), and in `paywallDismissed()`.
- **Test:** App XCTest: set `lastOutcome = .nothingToRestore`, call `present(.direct)`, assert `nil`.
- **Confidence:** High.

### MON-09 · P2 · If only some products load, there is a permanent skeleton and a dead buy button with no message
- **Where:** `AirlineEmpireApp/Sources/Monetization/Entitlements.swift:172-174`, `PaywallView.swift:154-166,202-203`, `PaywallComponents.swift:391-397`
- **What:** `loadFailure` is set only when *no* product loads. If one ID is missing (lifetime not cleared for sale in a storefront, or an App Store Connect state problem), that card shows "Loading price" forever. If it is the default `.weekly`, the buy button stays disabled ("Unlock Pro") with no Retry and no explanation.
- **Fix:** After a load, compute `missing = ProProduct.allCases.filter { byTier[$0] == nil }`. If it is not empty, set a soft failure ("Some plans are unavailable right now") and show Retry. Move `selection` to the first loaded tier when the selected one is missing (`PaywallView` `.onChange(of: entitlements.products.keys)`).
- **Test:** App XCTest using an `SKTestSession` configuration without lifetime: assert `loadFailure != nil` and that the default selection is buyable.
- **Confidence:** High.

### MON-10 · P3 · Subscribers have no way to buy Lifetime in the app
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Monetization/PaywallPolicy.swift:63`, `AirlineEmpireApp/Sources/Monetization/ProLock.swift:127-129`
- **What:** `allowsPresentation` refuses every gate for Pro, and `ProSection` hides "See what Pro unlocks" once `isPro`. A $8.99/week subscriber (the plan sold by default) cannot convert to the $49.99 Lifetime the docs call "the escape hatch". The Apple sheet only offers crossgrades within the group. This costs revenue and the goodwill of churn-prone payers.
- **Fix:** In `ProSection`, for `grantedBy?.isSubscription == true`, add the row "Switch to Lifetime — <price>" that calls `purchase(.lifetime)` directly, together with MON-04's reminder to cancel the subscription.
- **Test:** UI test with a weekly fixture, checking that the row exists.
- **Confidence:** High (code). This is a product decision.

### MON-11 · P3 · The renewal terms say they cover unused trials, but the clause is missing
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Monetization/PaywallContent.swift:134-145`
- **What:** The doc comment lists "what happens to an unused trial" as a load-bearing clause, but `subscriptionTerms` has no such sentence. Today the offer is pay-as-you-go, so nothing is wrong yet. But the code deliberately supports `.freeTrial` from a dashboard edit (`:155-156`), and then the forfeiture disclosure would be missing.
- **Fix:** Add "Any unused portion of a free trial is forfeited when you subscribe." Better, pass it in only when `introductoryOffer?.paymentMode == .freeTrial` (a `subscriptionTerms(for:)` builder). Fix the comment either way.
- **Test:** `subscriptionTermsCarryEveryRequiredClause`: add "forfeit" for the free-trial variant.
- **Confidence:** High.

### MON-12 · P3 · `periodName` mislabels any period other than 1 week or 1 year
- **Where:** `AirlineEmpireApp/Sources/Monetization/Entitlements.swift:484-495`, `PaywallComponents.swift:385`
- **What:** A 3- or 6-month plan becomes "month" ("$X per month" for a quarterly charge), a 2-month plan becomes "month", and a 3-day period becomes "day". It is only latent with today's P1W/P1Y, but the commitment sentence is a 3.1.2 surface and plans can be added from App Store Connect without a build.
- **Fix:** Reuse Core's `PaywallContent.span(value, unit)` (make it public) and phrase "per 3 months" / "every 3 months".
- **Test:** Core: `span(3, .month).text == "3 months"`, and a `commitment(… period: "3 months")` wording test.
- **Confidence:** High.

### MON-13 · P3 · Paywall header redraws every frame for the whole time the sheet is open
- **Where:** `AirlineEmpireApp/Sources/Monetization/PaywallComponents.swift:34-36,46-57`
- **What:** `TimelineView(.animation)` drives a `Canvas` at display rate (120 Hz on ProMotion). It keeps running during the 30% "hold" phase of every 9 s loop and while the header is scrolled off screen (the `VStack` is not lazy). That is constant GPU work on a sheet a player may read for minutes.
- **Fix:** `TimelineView(.animation(minimumInterval: 1/30, paused: phase >= 0.7))`, or switch to `.periodic` during the hold. Pause it when it is scrolled out of view.
- **Test:** None needed beyond the existing `PerformanceBaselineUITests` (add a paywall-open sample).
- **Confidence:** High.

### MON-14 · P3 · Opening the paywall from the menu decodes the whole content catalogue on the main thread
- **Where:** `AirlineEmpireApp/Sources/Monetization/PaywallView.swift:44-46`, `AirlineEmpireCore/Sources/AirlineEmpireCore/Content/ContentCatalog.swift:587-599`
- **What:** With no game open, `ContentCatalog.loadBundled()` decodes five JSON files on the main actor in `onAppear`, during the sheet's presentation animation. `NewGameView` has already loaded the same catalogue (`NewGameView.swift:133`).
- **Fix:** Pass the catalogue in from the presenter, or load it in `.task` with `Task.detached`. Or cache a shared catalogue in `GameController`.
- **Test:** Not needed.
- **Confidence:** High.

### MON-15 · P3 · Billing-retry status names no deadline
- **Where:** `AirlineEmpireApp/Sources/Monetization/ProLock.swift:204-207`
- **What:** "Your game is still unlocked until the billing grace period ends." The date is already available (`entitlement.gracePeriodExpiresAt`) but is not shown. There is also no button pointing to the fix (payment method).
- **Fix:** Append "(\(grace.formatted(date: .abbreviated, time: .omitted)))" and show the Manage subscription button (it already shows for subscriptions).
- **Test:** Not needed.
- **Confidence:** High.

### MON-16 · P3 · Benefit copy hard-codes catalogue numbers that the stats bar derives
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Monetization/PaywallContent.swift:62-65`
- **What:** "All 94 airports across nine regions … the twenty nearest" is typed. The same file argues numbers must never be typed (`:21-25`). It is correct today (94 airports, 9 `WorldRegion` cases, `freeAirportRadius = 20`) but will drift on the next content change.
- **Fix:** Make `benefits(catalog:)` interpolate `orderedAirportCodes.count`, `WorldRegion.allCases.count` and `ContentAccess.freeAirportRadius`. Or add a test that asserts the literals match.
- **Test:** Core: `benefits[1].detail.contains("\(catalog.orderedAirportCodes.count) airports")`.
- **Confidence:** High.

### MON-17 · P3 · Pending Ask to Buy plus closing the sheet counts as a refusal
- **Where:** `AirlineEmpireApp/Sources/Monetization/Entitlements.swift:460-463`
- **What:** On an unprompted sheet, `paywallDismissed()` records a decline whenever `!isPro`, including right after `.pending`. A child waiting for approval spends one of the four nudge refusals.
- **Fix:** `guard !isPro, lastOutcome != .pending else { return }`.
- **Test:** App XCTest with `askToBuyEnabled`.
- **Confidence:** High.

### MON-18 · P3 · `docs/MONETIZATION.md` contradicts the code
- **Where:** `docs/MONETIZATION.md:53` (says "Billing retry / grace period → **Yes**"; the code grants access only for a verified grace period, `ProEntitlement.swift:28-32`), `:292` ("`Entitlements` is the only file that imports StoreKit"; `ProLock.swift:2` and `RevenueCatReporting.swift:4` do too), `:314` ("A UI-test process is **Pro by default**"; `Entitlements.swift:104-110` makes it opt-in via `-AEUITestPro`), `:348` ("30 tests"; the count is stale), and §9 "not proven" (restore and the expiry path now have `StoreKitPurchaseTests`).
- **Fix:** Edit the table row to "Billing grace period (verified) → Yes; billing retry after grace → No", and update §7, §7.1 and §9.
- **Test:** Not applicable.
- **Confidence:** High.

---

Checked and found OK (not reported): restore messaging for lapsed and refunded purchases (fixed, `Entitlements.swift:284-300`); Manage subscription uses `.manageSubscriptionsSheet` and refreshes on close (`ProLock.swift:157-177`); the intro sentence comes from the offer's shape (`Entitlements.swift:505-534`); intro eligibility is refreshed when the paywall opens; the grace period offline when the transaction is still in `currentEntitlements` (`:350-370`); the listener starts before the first refresh; unverified transactions are not finished; the double-tap guard; prices are always StoreKit `displayPrice`/`priceFormatStyle`; privacy policy coverage of Game Center and RevenueCat (`site/privacy.html`); `PrivacyInfo.xcprivacy` (Purchase History, not linked, App Functionality + Analytics, matching RevenueCat's own anonymous-ID guidance; UserDefaults CA92.1; no other required-reason API found in App or Core); review notes match the products and the privacy label; terms page wording.

## Files touched by proposed fixes
- `AirlineEmpireApp/Sources/Monetization/Entitlements.swift` (MON-01, 02, 03, 04, 05, 06, 08, 09, 12, 17)
- `AirlineEmpireApp/Sources/Monetization/ProLock.swift` (MON-04, 05, 10, 15)
- `AirlineEmpireApp/Sources/Monetization/PurchaseFeedback.swift` (MON-05)
- `AirlineEmpireApp/Sources/Monetization/PaywallView.swift` (MON-09, 14)
- `AirlineEmpireApp/Sources/Monetization/PaywallComponents.swift` (MON-13)
- `AirlineEmpireApp/Sources/App/AirlineEmpireApp.swift` (MON-02: await the async nudge)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Monetization/PaywallContent.swift` (MON-07, 11, 12, 16)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Monetization/ProEntitlement.swift` (MON-06, optional pure tolerance helper)
- `AirlineEmpireCore/Tests/AirlineEmpireCoreTests/MonetizationTests.swift`
- `AirlineEmpireApp/Tests/StoreKitPurchaseTests.swift`
- `docs/MONETIZATION.md` (MON-18)
