import XCTest
import StoreKitTest

final class FreeTierUITests: AEUITestCase {
    override var usesProFixture: Bool { false }
    override var wantsSunriseWeek: Bool { false }

    /// Captures genuine purchase UI using the scheme's StoreKit products.
    /// This verifies disclosure and navigation, without making a purchase.
    func testPaywallDisclosuresAndReviewCaptures() throws {
        try verifyPaywall(arguments: [], capturePrefix: "IAP-")
    }

    func testPaywallPurchaseVisibleWithAccessibilityText() throws {
        try verifyPaywall(arguments: [
            "-UIPreferredContentSizeCategoryName",
            "UICTContentSizeCategoryAccessibilityL",
        ], capturePrefix: "KEY-00-paywall-accessibility-")
    }

    private func verifyPaywall(arguments: [String], capturePrefix: String) throws {
        // The scheme's Run action does not configure xcodebuild's Test action.
        // Activate the real StoreKit test server before launching the app.
        let store = try SKTestSession(configurationFileNamed: "AirlineEmpire")
        store.resetToDefaultState()
        store.clearTransactions()
        // These are already set by the configuration. Reapplying storefront
        // immediately after reset caused SKInternalErrorDomain 10 on the
        // simulator and left the first paywall without test prices.
        XCTAssertEqual(store.storefront, "USA")
        XCTAssertEqual(store.locale.identifier, "en_US")
        defer { store.clearTransactions(); store.resetToDefaultState() }
        launch(appearance: .light, arguments: ["-AEUITestFree"] + arguments)
        guard foundAirline(), openBriefing() else { return }
        let settings = app.buttons["Settings"]
        guard require(settings, "Settings"), tapWhenReady(settings) else { return }
        let pro = app.buttons["ae-settings-pro"]
        guard scrollUntil(pro, "Airline Empire Pro"), tapWhenReady(pro) else { return }

        let buy = app.buttons["ae-paywall-buy"]
        // Two claims, checked separately (TD-037). Where the button sits is
        // layout and holds from the first frame: it must exist, settle, and
        // be on screen without scrolling. Whether it has a price depends on
        // the StoreKit test server, which a cold simulator has taken more
        // than the old 20 s to answer — run 38160387690 failed "visible
        // without scrolling" on a button that was visible and hittable but
        // still disabled, reading "Unlock Pro" while prices loaded.
        guard require(buy, "The purchase button") else { return }
        let placed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            buy.exists && buy.isHittable
        }, object: nil)
        let placedResult = XCTWaiter.wait(for: [placed], timeout: 20)
        _ = waitUntilStill(buy)
        if placedResult != .completed || !app.frame.contains(buy.frame) {
            capture("KEY-00-\(capturePrefix)on-open-failure")
            print("PAYWALL purchase exists=\(buy.exists) hittable=\(buy.isHittable) frame=\(buy.frame) label=\(buy.label)")
        }
        XCTAssertEqual(placedResult, .completed,
                      "Purchase must be visible when the paywall opens, without scrolling")
        XCTAssertTrue(app.frame.contains(buy.frame),
                      "The whole purchase button must fit inside the initial viewport")
        guard waitForPrices(buy, capturePrefix: capturePrefix) else { return }
        _ = waitUntilStill(buy)
        capture("KEY-00-\(capturePrefix)on-open")

        let paywallScroll = app.scrollViews["ae-paywall-content"]
        for tier in ["weekly", "yearly", "lifetime"] {
            let plan = app.buttons["ae-paywall-plan-com.airlineempire.game.pro.\(tier)"]
            guard scrollPaywallUntil(plan, "the \(tier) plan", in: paywallScroll) else { return }
            // XCTest can report a card behind the fixed checkout as hittable.
            // Tap only the portion we have verified is above that checkout.
            let visiblePlan = plan.frame.intersection(paywallViewport(in: paywallScroll))
            guard !visiblePlan.isNull, visiblePlan.height >= 32 else {
                XCTFail("The plan must have a visible tap target above checkout")
                return
            }
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: visiblePlan.midX - app.frame.minX,
                                     dy: visiblePlan.midY - app.frame.minY)).tap()
            let selected = app.staticTexts["ae-paywall-selected-plan"]
            let expectedName = ["weekly": "Pro Weekly", "yearly": "Pro Yearly",
                                "lifetime": "Pro Lifetime"][tier]!
            let changed = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                selected.exists && selected.label == expectedName
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 10), .completed,
                           "Selecting a plan must update checkout without starting a purchase")
            XCTAssertTrue(buy.isHittable,
                          "The purchase button must remain visible while selecting plans")
            let loaded = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                buy.exists && buy.isEnabled
            }, object: nil)
            let loadingResult = XCTWaiter.wait(for: [loaded], timeout: 20)
            if loadingResult != .completed { capture("KEY-00-IAP-products-unavailable") }
            XCTAssertEqual(loadingResult, .completed,
                           "Real StoreKit test products must load before photographing the paywall")
            let commitment = app.staticTexts["ae-paywall-commitment"]
            XCTAssertTrue(commitment.exists)
            XCTAssertFalse(commitment.label.isEmpty)
            XCTAssertTrue(app.frame.contains(commitment.frame),
                          "The full billing disclosure must stay visible with the button")
            XCTAssertLessThanOrEqual(commitment.frame.maxY, buy.frame.minY)
            _ = waitUntilStill(buy)
            capture("\(capturePrefix)\(tier)")
        }
        let restore = app.buttons["ae-paywall-restore"]
        XCTAssertTrue(scrollPaywallUntil(restore, "Restore Purchases and legal links",
                                        in: paywallScroll))
        XCTAssertTrue(app.buttons["Terms of Use"].exists)
        XCTAssertTrue(app.buttons["Privacy Policy"].exists)
    }

    /// Waits for the StoreKit test products to price the buy button.
    ///
    /// Generous, because the wait is on the simulator's StoreKit service
    /// rather than on the app. A load that failed outright shows the
    /// paywall's own Retry; it is used once, as a player would.
    private func waitForPrices(_ buy: XCUIElement, capturePrefix: String) -> Bool {
        let priced = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            buy.exists && buy.isEnabled
        }, object: nil)
        var result = XCTWaiter.wait(for: [priced], timeout: 45)
        let retry = app.scrollViews["ae-paywall-content"].buttons["Retry"]
        if result != .completed, retry.exists, retry.isHittable {
            retry.tap()
            result = XCTWaiter.wait(for: [priced], timeout: 45)
        }
        if result != .completed {
            capture("KEY-00-\(capturePrefix)prices-unavailable")
            print("PAYWALL purchase exists=\(buy.exists) enabled=\(buy.isEnabled) label=\(buy.label) retry=\(retry.exists)")
        }
        XCTAssertEqual(result, .completed,
                       "Real StoreKit test products must load before photographing the paywall")
        return result == .completed
    }

    private func paywallViewport(in scroll: XCUIElement) -> CGRect {
        let frame = scroll.frame.intersection(app.frame)
        // The label is padded 16 points inside the fixed checkout.
        let bottom = min(frame.maxY,
                         app.staticTexts["ae-paywall-selected-plan"].frame.minY - 20)
        return CGRect(x: frame.minX + 8, y: frame.minY + 8,
                      width: max(0, frame.width - 16),
                      height: max(0, bottom - frame.minY - 8))
    }

    private func scrollPaywallUntil(_ element: XCUIElement, _ what: String,
                                    in scroll: XCUIElement) -> Bool {
        for _ in 0..<30 {
            if element.exists && element.isHittable, element.frame.height > 0,
               element.frame.intersection(paywallViewport(in: scroll)).height >= min(32, element.frame.height) {
                _ = waitUntilStill(element)
                if element.frame.intersection(paywallViewport(in: scroll)).height >= min(32, element.frame.height) {
                    return true
                }
            }
            // safeAreaInset reserves content space, but XCTest still reports
            // the scroll view's frame behind checkout. At accessibility size
            // a 75%-height gesture starts on the fixed footer and cannot scroll.
            // Restrict the gesture to the visible content above the plan label.
            let checkoutTop = app.staticTexts["ae-paywall-selected-plan"].frame.minY
            let visibleHeight = min(scroll.frame.maxY, checkoutTop) - scroll.frame.minY
            guard visibleHeight > 44 else { break }
            let top = scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0))
            top.withOffset(CGVector(dx: 0, dy: visibleHeight * 0.65))
                .press(forDuration: 0.05,
                       thenDragTo: top.withOffset(CGVector(dx: 0, dy: visibleHeight * 0.25)))
        }
        capture("KEY-00-paywall-missing-\(what)")
        XCTFail("\(what) must remain reachable above the fixed purchase area")
        return false
    }

    func testSuccessfulSaveShowsSessionSummary() {
        launch(appearance: .light, arguments: ["-AEUITestFree"])
        guard foundAirline(), openBriefing() else { return }
        // Every tap in this journey waits for a hittable control (audit
        // CI-06): bare taps here were the Launch-safety flake sources, on
        // runners TD-037 measured 1.7-4x slower than a desk.
        let settings = app.buttons["Settings"]
        guard require(settings, "Settings"), tapWhenReady(settings) else { return }
        let save = app.buttons["Save and quit to menu"]
        guard scrollUntil(save, "Save and quit to menu"), tapWhenReady(save) else { return }
        let report = app.descendants(matching: .any)["ae-session-report"]
        XCTAssertTrue(report.waitForExistence(timeout: 15))
        let caption = app.staticTexts["Since you opened this campaign"]
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
            !app.navigationBars["Settings"].exists && caption.isHittable
        }, object: nil)
        let visibilityResult = XCTWaiter.wait(for: [visible], timeout: 10)
        _ = waitUntilStill(caption)
        // Capture failures too. The card's layout container is not a hit
        // target; visibility must be checked on the text the player reads.
        capture("FREE-saved-session-summary")
        XCTAssertEqual(visibilityResult, .completed,
                       "Settings must dismiss before the saved-session recap is usable")
        XCTAssertTrue(caption.exists)
        XCTAssertFalse(app.alerts["Save"].exists, "A save alert must not cover the recap")

        let newAirline = app.buttons["ae-menu-new-airline"]
        guard revealMenuControl(newAirline, "the saved menu's new airline action"), tapWhenReady(newAirline) else { return }
        let lockedFound = app.buttons["Found another airline, requires Pro"]
        XCTAssertTrue(lockedFound.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Extra airlines require Pro. Your current save stays safe."].exists)
        checkpoint("MENU-free-extra-airline")
        guard tapWhenReady(app.buttons["Menu"]) else { return }
        let resume = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "ae-menu-continue-")).firstMatch
        guard revealMenuControl(resume, "Continue after leaving the founding draft"), tapWhenReady(resume) else { return }
        XCTAssertNotNil(waitForTab("Home", timeout: 15), "The saved airline must still resume")
    }

    func testFreePlayerReachesGameWithoutFoundingPaywall() {
        launch(appearance: .light, arguments: ["-AEUITestFree"])
        guard foundAirline() else { return }
        XCTAssertNotNil(waitForTab("Home", timeout: 15))
        XCTAssertFalse(app.buttons["ae-paywall-buy"].exists,
                       "The first Pro offer must wait until the player completes a flight.")
        XCTAssertTrue(app.buttons["Advance to next morning"].waitForExistence(timeout: 15))
        capture("FREE-first-airline-before-first-flight")
    }
}
