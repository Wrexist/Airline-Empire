import XCTest

/// The world comes to a start it never came to (AE-039, docs/HORIZON_AUDIT.md).
///
/// AE-038's world-initiated arrival lived in New York, and it turned out to
/// be an artefact: the regional rival's turboprops lost money on every
/// rotation of that pair, and once markets are ranked by what an airframe
/// day sells it never opens it. Munich is the start the measured ranking
/// reaches, in every seed: `MunichHorizonTests` plays this exact script on
/// seed 2030 and measures PacificBlue, the low-cost carrier based at
/// Istanbul, opening Munich–Istanbul on day 33 at $142 against the
/// player's $167; a month later the player holds 39%, trailing on fare,
/// with a rotation to spare; one more rotation keeps the money, a fare cut
/// keeps the share. This journey plays that world in the simulator and
/// photographs what the player sees.
final class HorizonArrivalUITests: AEUITestCase {

    func testARivalComesToMunich() throws {
        launch(appearance: .light)
        guard foundAirline(seed: "2030", home: (code: "MUC", city: "Munich")) else { return }

        // ── January: the guided first route, Munich–Istanbul ────────────────
        guard openAircraftMarket() else { return }
        guard leaseAnAircraft(model: "PA-184") else { return }
        guard openRouteBySearch(city: "Istanbul", code: "IST") else { return }
        guard assignFirstAircraft() else { return }

        // ── February: a used narrowbody, a lease, the two suggested markets ─
        guard advanceMornings(until: "2030-02", cap: 34) else {
            XCTFail("The sunrise control could not reach February.")
            return
        }
        guard openAircraftMarket() else { return }
        let usedDeal = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@",
            "ae-deal-buy-used", "MR-180")).firstMatch
        guard scrollUntil(usedDeal, "the used-deal card in the market") else { return }
        usedDeal.tap()
        Thread.sleep(forTimeInterval: 0.5)
        let buyUsed = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@",
            "ae-market-buy-used", "MR-180")).firstMatch
        // The signature is a separate lazy List row below the deal cards.
        guard scrollUntil(buyUsed, "the buy-used commit row") else { return }
        buyUsed.tap()
        let confirmUsed = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Buy used")).firstMatch
        if confirmUsed.waitForExistence(timeout: 4) { confirmUsed.tap() }
        let fleetRow = app.descendants(matching: .any)
            .matching(identifier: "ae-fleet-row").firstMatch
        guard require(fleetRow, "the fleet after the used purchase", timeout: 10) else { return }
        guard openAircraftMarket() else { return }
        guard leaseAnAircraft(model: "PA-184") else { return }
        // The ranked markets are on the briefing's Next Moves card (AE-048).
        // The map home's own row offers one move, and with two aircraft just
        // bought that move is correctly "put them to work", not "grow".
        guard openBriefing() else { return }
        for attempt in 1...2 {
            let suggestion = app.buttons.matching(NSPredicate(
                format: "label CONTAINS %@", "→")).firstMatch
            // Optional by design: after the first route the briefing may
            // have no second suggestion, and the board check below decides.
            guard tapWhenReady(suggestion, required: false) else {
                checkpoint("HZ-FEB-SUGGESTION-NO-TAP-\(attempt)")
                break
            }
            let commit = app.buttons.matching(identifier: "ae-route-open").firstMatch
            if commit.waitForExistence(timeout: 8), commit.isEnabled {
                commit.tap()
                finishRouteSetup()
                Thread.sleep(forTimeInterval: 1)
            } else {
                checkpoint("HZ-FEB-ROUTE-SHEET-STUCK-\(attempt)")
                if app.buttons["Done"].exists { app.buttons["Done"].tap() }
                if app.buttons["Cancel"].exists { app.buttons["Cancel"].tap() }
            }
            guard openBriefing() else { break }
        }
        closeBriefing()
        guard openAirlineSection("Routes") else { return }
        let bare = assignAllBareRoutes()
        XCTAssertEqual(bare, 0, "\(bare) route(s) have no aircraft after February.")
        checkpoint("HZ-network-after-february")

        // ── HORIZON-KEY-01 · before: Munich–Istanbul is the player's alone ─
        guard advanceMornings(until: "2030-02-02", cap: 3) else {
            XCTFail("The sunrise control could not reach February 2.")
            return
        }
        checkpoint("HZ1-home-before-the-world-moves")
        guard openRouteDetail(containing: "IST") else { return }
        let alone = app.staticTexts["Nobody. This market is yours alone — for now."]
        if !alone.waitForExistence(timeout: 6) { capture(Self.logPrefix + "HZ1-ISTANBUL-NOT-ALONE") }
        checkpoint("HZ1-route-before-the-world-moves")
        backButton.tap()

        // ── HORIZON-KEY-02/03 · the morning after: Home says who and where ──
        guard advanceMornings(until: "2030-02-04", cap: 4) else {
            XCTFail("The sunrise control could not reach February 4.")
            return
        }
        // The rival-pressure card and the operations feed are in the briefing
        // since AE-048; the map says the date, and this is what it says about
        // the world.
        guard openBriefing() else { return }
        let entered = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", "PacificBlue", "entered your")).firstMatch
        let found = entered.waitForExistence(timeout: 8)
        if !found { capture(Self.logPrefix + "HZ2-NO-ENTRY-HEADLINE") }
        continueAfterFailure = true
        XCTAssertTrue(found, """
            The briefing does not say that PacificBlue entered the player's \
            market the morning after it did — the world-initiated event on a \
            start the world never came to before this phase.
            """)
        checkpoint("HZ2-home-rival-entered")
        closeBriefing()
        guard openRouteDetail(containing: "IST") else { return }
        checkpoint("HZ3-route-morning-after-entry")
        backButton.tap()

        // ── HORIZON-KEY-04 · a month on: the split and what it costs ───────
        guard advanceMornings(until: "2030-03-05", cap: 34) else {
            XCTFail("The sunrise control could not reach March 5.")
            return
        }
        checkpoint("HZ4-home-a-month-on")
        guard openRouteDetail(containing: "IST") else { return }
        let standing = app.descendants(matching: .any)
            .matching(identifier: "ae-route-standing").firstMatch
        XCTAssertTrue(standing.waitForExistence(timeout: 8), """
            A month after a rival came to Munich–Istanbul the route screen has \
            no standing sentence.
            """)
        checkpoint("HZ4-route-a-month-on")
        let response = app.descendants(matching: .any)
            .matching(identifier: "ae-route-response").firstMatch
        if scrollUntil(response, "the response line on Munich–Istanbul") {
            checkpoint("HZ5-response-line")
        }

        // ── HORIZON-KEY-05 · the response: one more rotation ───────────────
        // The twin measured the choice: a tenth off the fare buys share and
        // costs money; another rotation on the aircraft already there earns
        // more. The journey takes the rotation.
        for _ in 0..<8 { app.swipeDown() }
        let planning = app.buttons["ae-route-tab-Pricing & Schedule"]
        if !planning.isHittable { app.buttons["ae-route-tab-Competition"].swipeRight() }
        planning.tap()
        // The plan's frequency is a Stepper identified as `ae-route-frequency`.
        // Its accessibility tree (run 35496119843) gives the two controls their
        // own identifiers — `ae-route-frequency-Decrement` and
        // `ae-route-frequency-Increment` — with labels like "2 round trips/day,
        // Increment". The old route sheet answered to a bare "Increment", which
        // no longer exists, so try the shapes it has taken and take the first
        // that is genuinely reachable.
        var candidates: [XCUIElement] = [
            app.buttons["ae-route-frequency-Increment"],
            app.buttons.matching(NSPredicate(
                format: "label CONTAINS %@", "Increment")).firstMatch,
            app.buttons["Increment"].firstMatch,
        ]
        let identified = app.buttons.matching(identifier: "ae-route-frequency")
        if identified.count >= 2 { candidates.append(identified.element(boundBy: identified.count - 1)) }
        // A local probe, not `scrollUntil`: that helper fails the test when an
        // element is missing, and the whole point here is that only one of the
        // shapes is present.
        func reachable(_ element: XCUIElement) -> Bool {
            for _ in 0..<4 {
                if element.exists, element.isHittable { return true }
                app.swipeUp()
            }
            return element.exists && element.isHittable
        }
        guard let increment = candidates.first(where: reachable),
              tapWhenReady(increment) else {
            XCTFail("No frequency control on the route plan was reachable.")
            return
        }
        let apply = app.buttons["ae-route-plan-apply"]
        guard scrollUntil(apply, "the route plan commit") else { return }
        apply.tap()
        let confirm = app.buttons["Confirm Route Plan"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()
        XCTAssertTrue(app.staticTexts["Route plan saved"].waitForExistence(timeout: 10))
        checkpoint("HZ5-after-response")
        backButton.tap()

        // ── HORIZON-KEY-06 · two weeks later: the world after the response ─
        guard advanceMornings(until: "2030-03-19", cap: 18) else {
            XCTFail("The sunrise control could not reach March 19.")
            return
        }
        checkpoint("HZ6-home-after-response")
        guard openRouteDetail(containing: "IST") else { return }
        checkpoint("HZ6-route-after-response")
        backButton.tap()
        openTab("World")
        checkpoint("HZ6-world-hub-after-response")
    }

    // MARK: - Helpers

    private func openRouteDetail(containing code: String) -> Bool {
        guard openAirlineSection("Routes") else { return false }
        let row = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@",
                                  "ae-route-row", code)).firstMatch
        guard row.waitForExistence(timeout: 8) else {
            capture(Self.logPrefix + "HZ-NO-\(code)-ROW-ON-BOARD")
            XCTFail("The Routes board shows no \(code) row.")
            return false
        }
        guard tapWhenReady(row) else {
            capture(Self.logPrefix + "HZ-\(code)-ROW-NO-TAP")
            XCTFail("The \(code) row did not accept a tap.")
            return false
        }
        let competition = app.buttons["ae-route-tab-Competition"]
        guard competition.waitForExistence(timeout: 8) else { XCTFail("Missing Competition tab"); return false }
        if !competition.isHittable { app.buttons["ae-route-tab-Aircraft"].swipeLeft() }
        competition.tap()
        let header = app.staticTexts.matching(NSPredicate(format: "label ==[c] %@", "WHO ELSE FLIES THIS")).firstMatch
        if header.waitForExistence(timeout: 8) { return true }
        return scrollUntil(header, "the competition section on the route screen")
    }
}
