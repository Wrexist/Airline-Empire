import XCTest

/// Shared helpers for the UI target.
///
/// Two jobs: capturing evidence, and asserting the thing BUG-035 proved no
/// existing check could see — **where** an element is, not merely whether it
/// exists.
class AEUITestCase: XCTestCase {

    var app: XCUIApplication!

    /// Screenshots whose names start with this go into the CI job log as
    /// base64, downscaled; everything else lives only in the result bundle.
    ///
    /// The bound is the point. The log carries roughly 200 lines per screen,
    /// so an unbounded set silently pushes the earliest images out of reach of
    /// any practical `tail` (TD-020) — and the ones pushed out are the early
    /// journey steps, which are the ones worth seeing. Marking a checkpoint is
    /// therefore a deliberate act with a visible cost.
    static let logPrefix = "KEY-"

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app = XCUIApplication()
        app.launchEnvironment["AE_UI_TEST_SAVE_ID"] = UUID().uuidString
        if usesProFixture { app.launchArguments.append("-AEUITestPro") }
        // The week control beside the sunrise, for the journeys only: the
        // two long journeys tapped the sunrise ninety and a hundred and ten
        // times, at several seconds of simulator settling each, and run
        // 123's UI step took 48 minutes. Seven mornings per tap is the same
        // engine calls with one refresh at the end. The measurement pass
        // opts out (below): its numbers are only comparable with the ones
        // already recorded if the screen it measures is the shipped one.
        if wantsSunriseWeek {
            app.launchArguments.append("-AEUITestSunriseWeek")
        }
    }

    /// Whether this class wants the journeys' week control on screen.
    /// `PerformanceBaselineUITests` says no — see `setUp`.
    var wantsSunriseWeek: Bool { true }
    var usesProFixture: Bool { true }

    /// The navigation bar's Back button. Not the bar's first button: on
    /// iPhone Duo the iOS 27.1 SDK moves Back into a vertical bar on the
    /// trailing edge, and the first button is then the screen's leading
    /// item — the clock's speed menu (run 39138961381). That vertical bar is
    /// a `Toolbar` element, not part of the navigation bar (run
    /// 39141479458's hierarchy), so Back is looked for anywhere, the first
    /// hittable one winning. Where there is no system Back, the navigation
    /// bar's first button, as before.
    var backButton: XCUIElement {
        let system = app.buttons.matching(identifier: "BackButton")
        for index in 0..<system.count where system.element(boundBy: index).isHittable {
            return system.element(boundBy: index)
        }
        return app.navigationBars.buttons.element(boundBy: 0)
    }

    override func tearDown() {
        if let run = testRun, run.failureCount > 0 {
            // A device capture still works when the app has exited or a
            // keyboard/scroll failure prevents resolving its own screenshot.
            let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            shot.name = Self.logPrefix + "FAIL-" + name
            shot.lifetime = .keepAlways
            add(shot)
            if app.state == .runningForeground {
                // Keep frames and labels alongside the image: a visible
                // control and XCTest's snapshot can disagree after scrolling.
                print("AX hierarchy after failure in \(name):\n\(app.debugDescription)")
            }
        }
        // Orientation is the simulator's, not the app's, so it outlives the
        // test. HubViewUITests and MapCameraUITests turn the device on its
        // side and restored portrait only on their success path; with
        // `continueAfterFailure = false` one failure left every later class
        // in the same xcodebuild run in landscape (audit CI-07). After the
        // failure capture above, so that frame shows what the test saw.
        if XCUIDevice.shared.orientation != .portrait {
            XCUIDevice.shared.orientation = .portrait
        }
        app = nil
        super.tearDown()
    }

    /// The appearance the simulator is currently in, across tests in a run.
    ///
    /// Static on purpose. `XCUIDevice.appearance` drives the *simulator*, and
    /// switching it is a system-wide animation, not a per-process flag —
    /// setting it before every launch made two of six tests fail on the first
    /// run with "Timed out while launching application via Xcode" and "Failed
    /// to get background assertion for target app with pid 0". Neither was an
    /// app defect; both were the harness fighting the simulator.
    ///
    /// Tracking the current value turns six switches into at most two.
    private static var currentAppearance: XCUIDevice.Appearance?

    /// Put the simulator into an appearance, if it is not already there.
    private func applyAppearance(_ appearance: XCUIDevice.Appearance,
                                 settle: TimeInterval) {
        guard Self.currentAppearance != appearance else { return }
        XCUIDevice.shared.appearance = appearance
        Self.currentAppearance = appearance
        // Let the switch finish. Launching into a system-wide appearance
        // animation is what produced the two failures above; this is a
        // settle, not a guess at a race.
        Thread.sleep(forTimeInterval: settle)
    }

    /// Launch in a named appearance, optionally with extra launch arguments
    /// (a Dynamic Type override, the test probes).
    func launch(appearance: XCUIDevice.Appearance,
                arguments: [String] = []) {
        applyAppearance(appearance, settle: 3)
        app.launchArguments.append(contentsOf: arguments)
        app.launch()
    }

    /// How the appearance under test was actually achieved. Screenshots are
    /// named with it, so an image can never imply more than it proved.
    enum AppearanceRoute: String {
        /// The simulator itself was switched. What a player would see.
        case system = "dark"
        /// The simulator refused, so the app was asked to pin the scheme.
        /// Proves the app renders correctly in dark; does not prove the app
        /// follows the system setting.
        case forced = "darkforced"
    }

    private(set) var appearanceRoute: AppearanceRoute = .system

    /// Reach the game shell in a named appearance, having proved the
    /// appearance actually took — and retrying the launch if it did not.
    ///
    /// **This replaces a guard that did not work.** The first version asked
    /// the question on the new-game screen, which `NewGameView` pins to dark
    /// with `.preferredColorScheme(.dark)` because it is a presentation
    /// surface. So the answer there is "dark" whatever the simulator is
    /// doing: the dark test passed for the wrong reason and captured five
    /// light screens named "dark", and the light test failed with the
    /// self-refuting message "Asked for light appearance; the app reports
    /// light."
    ///
    /// Appearance only varies once the game is running, so that is where it
    /// has to be asked. The retry is here because the switch is a system-wide
    /// animation with no completion to wait on: a fixed sleep either wastes
    /// time or loses the race, and re-launching until the app agrees loses
    /// neither.
    ///
    /// If the simulator will not switch at all — which is what the CI runner
    /// does — it falls back to asking the app to pin the scheme, and records
    /// that in `appearanceRoute` so no screenshot can overstate what it shows.
    @discardableResult
    func reachGameplay(in appearance: XCUIDevice.Appearance) -> Bool {
        let wanted = appearance == .dark ? "dark" : "light"
        appearanceRoute = .system
        for attempt in 1...3 {
            applyAppearance(appearance, settle: attempt == 1 ? 3 : 6)
            app.launch()
            guard foundAirline() else { return false }
            if rendersAppearance(appearance) { return true }
            guard attempt < 3 else { break }
            // Force the next pass to re-apply and wait longer.
            app.terminate()
            Self.currentAppearance = nil
        }

        // The simulator would not switch. Three launches at up to six seconds
        // of settle is past the point where waiting longer is the answer.
        //
        // Rather than lose dark coverage entirely, ask the app to pin the
        // scheme itself, and record in every screenshot name that this is how
        // it was obtained. The two are not the same claim: this proves the
        // app *renders* correctly in dark, and says nothing about whether it
        // follows the system setting. Naming the route is what keeps the
        // weaker claim from being read as the stronger one — which is the
        // whole failure this guard exists to prevent.
        guard appearance == .dark else {
            capture(Self.logPrefix + "APPEARANCE-MISMATCH")
            XCTFail("""
                Asked for light appearance and the shell reports \
                \(reportedAppearance() ?? "nothing") after three launches.
                """)
            return false
        }
        app.terminate()
        app.launchArguments.append("-AEUITestDarkAppearance")
        app.launch()
        guard foundAirline() else { return false }
        if rendersAppearance(.dark) {
            appearanceRoute = .forced
            return true
        }

        capture(Self.logPrefix + "APPEARANCE-MISMATCH")
        let reported = reportedAppearance() ?? "no appearance at all"
        XCTFail("""
            Asked for \(wanted) appearance; the simulator would not switch \
            after three launches, and the app's own override did not take \
            either — the shell still reports \(reported). Screenshots from \
            this test would be mislabelled, so it fails rather than producing \
            false evidence.
            """)
        return false
    }

    /// What the running app says it is rendering in, or nil if it says
    /// nothing. Non-failing: the caller decides what to do about it.
    private func reportedAppearance() -> String? {
        if app.descendants(matching: .any)["ae-appearance-dark"].exists { return "dark" }
        if app.descendants(matching: .any)["ae-appearance-light"].exists { return "light" }
        return nil
    }

    private func rendersAppearance(_ appearance: XCUIDevice.Appearance) -> Bool {
        let wanted = appearance == .dark ? "ae-appearance-dark" : "ae-appearance-light"
        return app.descendants(matching: .any)[wanted].waitForExistence(timeout: 10)
    }

    // MARK: Evidence

    /// Attach the current screen. Prefix with `logPrefix` to also print it
    /// into the CI log.
    func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// A journey checkpoint: attached to the bundle *and* printed to the log.
    func checkpoint(_ name: String) {
        capture(Self.logPrefix + name)
    }

    @discardableResult
    func require(_ element: XCUIElement, _ what: String,
                 timeout: TimeInterval = 25) -> Bool {
        let found = element.waitForExistence(timeout: timeout)
        if !found {
            capture(Self.logPrefix + "MISSING-\(what)")
            XCTFail("\(what) never appeared. Screenshot attached.")
        }
        return found
    }

    /// Wait for an element, scrolling if it is not on screen yet.
    ///
    /// SwiftUI only realises the rows a scroll view has actually laid out, so
    /// a control below the fold is not "not yet visible" to XCUITest — it does
    /// not exist. The aircraft market is the case that proved it: its header
    /// is a cash line, a sort picker, an era switch and two steppers, which is
    /// most of a phone screen before the first aircraft card begins. A query
    /// for the Lease button found nothing and the test reported the app had no
    /// Lease action, which was not true.
    @discardableResult
    func scrollUntil(_ element: XCUIElement, _ what: String,
                     swipes: Int = 8, in container: XCUIElement? = nil) -> Bool {
        func reached() -> Bool {
            element.exists && (container == nil || element.isHittable)
        }
        for _ in 0..<swipes {
            if reached() { break }
            if let container {
                // A whole-iPad swipe can jump over a row inside a small
                // sheet. Move a fraction of the actual list's viewport.
                let start = container.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
                let end = container.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.4))
                start.press(forDuration: 0.05, thenDragTo: end)
            } else {
                app.swipeUp()
            }
        }
        guard reached() else {
            capture(Self.logPrefix + "MISSING-\(what)")
            XCTFail("\(what) never appeared, after scrolling \(swipes) times.")
            return false
        }
        // Let the scroll's inertia finish before anyone taps. A tap resolves
        // the element's frame at tap time, and a list still settling moved
        // the Lease row far enough that the tap landed on the Buy-used row
        // directly above it — the "Buy used (8y)?" dialog in main run 59's
        // MARKET-DID-NOT-CLOSE screenshot is that exact miss, photographed.
        Thread.sleep(forTimeInterval: 0.8)
        return true
    }

    // MARK: Layout assertions (TD-019)

    /// The window, as the coordinate space every assertion below is relative
    /// to. Fractions rather than points: a rule written in points is a rule
    /// that only holds on the device it was written on.
    /// Wait until an element has stopped moving, then report whether it did.
    ///
    /// A coordinate tap resolves the element's frame and then fires at that
    /// point, so a row still carrying scroll momentum is tapped where it
    /// *was*. In this project that shows up as one specific failure: the tap
    /// aimed at "Lease" opens the **"Buy used (8y)?"** dialog, the row
    /// immediately above it — photographed in runs 59, 61 and 78, and every
    /// time with a healthy market underneath. Two consecutive frame reads
    /// that agree is enough; the poll is cheap and the alternative is a fixed
    /// sleep long enough for the worst case, which is slower and still a
    /// guess.
    @discardableResult
    func waitUntilStill(_ element: XCUIElement,
                        timeout: TimeInterval = 4) -> Bool {
        guard element.exists else { return false }
        var last = element.frame
        var agreements = 0
        var samples = 0
        let deadline = Date().addingTimeInterval(timeout)
        // An AX snapshot can itself take longer than the polling budget on
        // a hosted simulator. Still take the two comparisons this assertion
        // requires; a slow first query is not evidence of a moving frame.
        while samples < 2 || Date() < deadline {
            Thread.sleep(forTimeInterval: 0.15)
            guard element.exists else { return false }
            let now = element.frame
            samples += 1
            if abs(now.midY - last.midY) < 0.5, abs(now.midX - last.midX) < 0.5 {
                agreements += 1
                if agreements >= 2 { return true }
            } else {
                agreements = 0
            }
            last = now
        }
        return false
    }

    var window: CGRect { app.windows.firstMatch.frame }

    /// Fails when an element sits lower down the screen than it should.
    ///
    /// **This is the BUG-035 assertion.** That defect put the Network tab's
    /// section picker — the control the whole tab is navigated by — about 40%
    /// of the way down the screen with nothing above it, because a compact
    /// empty state centred in a parent it did not fill and `safeAreaInset`
    /// then anchored to the content's top edge.
    ///
    /// Everything that existed at the time passed: it compiled, it parsed, 412
    /// Core tests were green, and the UI smoke test found the picker and
    /// tapped it successfully. All of those ask whether an element *exists*.
    /// None asks where.
    ///
    /// Deliberately a generous fraction rather than a pixel: the aim is to
    /// catch a control that has floated into dead space, not to freeze a
    /// layout. A test that fails on every intentional nudge gets disabled.
    func assertNear(_ element: XCUIElement, top fraction: CGFloat,
                    _ what: String,
                    file: StaticString = #filePath, line: UInt = #line) {
        guard element.exists else {
            XCTFail("\(what) does not exist, so its position cannot be checked",
                    file: file, line: line)
            return
        }
        let limit = window.minY + window.height * fraction
        let actual = element.frame.minY
        if actual > limit {
            capture(Self.logPrefix + "LAYOUT-\(what)")
            let percent = Int(((actual - window.minY) / window.height) * 100)
            XCTFail("""
                \(what) starts \(percent)% down the screen; it should be within \
                the top \(Int(fraction * 100))%. This is the BUG-035 shape: a \
                control floating in dead space. Screenshot attached.
                """, file: file, line: line)
        }
    }

    /// Fails when `lower` is not below `upper`. Reading order as a rule,
    /// which survives any device size.
    func assertBelow(_ lower: XCUIElement, _ upper: XCUIElement,
                     _ what: String,
                     file: StaticString = #filePath, line: UInt = #line) {
        guard lower.exists, upper.exists else {
            XCTFail("\(what): both elements must exist to compare them",
                    file: file, line: line)
            return
        }
        XCTAssertGreaterThan(lower.frame.minY, upper.frame.minY,
                             "\(what) is not below what it should follow",
                             file: file, line: line)
    }

    /// Fails when two related elements have drifted far apart — the other
    /// half of BUG-035, where the empty-state card sat a long way under the
    /// picker that introduced it.
    func assertClose(_ a: XCUIElement, _ b: XCUIElement,
                     within fraction: CGFloat, _ what: String,
                     file: StaticString = #filePath, line: UInt = #line) {
        guard a.exists, b.exists else {
            XCTFail("\(what): both elements must exist", file: file, line: line)
            return
        }
        let gap = abs(b.frame.minY - a.frame.maxY)
        let limit = window.height * fraction
        if gap > limit {
            capture(Self.logPrefix + "GAP-\(what)")
            XCTFail("""
                \(what): \(Int(gap)) pt of empty space between two related \
                elements, more than the \(Int(fraction * 100))% of the screen \
                allowed. Screenshot attached.
                """, file: file, line: line)
        }
    }

    /// Fails when an element is hidden behind the tab bar — visible to a
    /// query, invisible to a player.
    func assertNotUnderTabBar(_ element: XCUIElement, _ what: String,
                              file: StaticString = #filePath, line: UInt = #line) {
        let tabBar = app.tabBars.firstMatch
        guard element.exists, tabBar.exists else { return }
        if element.frame.midY > tabBar.frame.minY {
            capture(Self.logPrefix + "OBSCURED-\(what)")
            XCTFail("\(what) sits under the tab bar and cannot be tapped",
                    file: file, line: line)
        }
    }

    /// Tap something only if it is still there and still tappable.
    ///
    /// `if element.exists { element.tap() }` is a race, and it lost: the
    /// market sheet dismisses itself on a successful lease, so `Done` existed
    /// when it was asked and was gone a frame later — "Failed to tap Done: No
    /// matches found". The settle lets a dismissal finish before the question
    /// is asked, and `isHittable` re-queries rather than trusting the earlier
    /// answer.
    @discardableResult
    func tapIfPresent(_ element: XCUIElement,
                      settle: TimeInterval = 0.6) -> Bool {
        Thread.sleep(forTimeInterval: settle)
        guard element.exists, element.isHittable else { return false }
        element.tap()
        return true
    }

    /// Lease the first aircraft the market will sell this airline, and prove
    /// the sheet closed behind it.
    ///
    /// One implementation for both journeys that need an aircraft. It was two,
    /// and they drifted: one failed on a `Done` that had already dismissed
    /// itself, the other sailed past a sheet that had *not* dismissed and then
    /// reported that the routes board was missing — from behind the market,
    /// which was still covering it.
    ///
    /// The market reviews acquisition in place. Query its explicit confirmation
    /// identifier because the underlying purchase row also describes a lease.
    /// How a completed lease is proved, which depends on where the market was
    /// opened from.
    ///
    /// This helper confirmed a lease by waiting for the market sheet to close
    /// *and* for a row on the fleet board behind it. AE-048 gave the market a
    /// second, legitimate entry point — the map home's own "Get an aircraft"
    /// row — and behind that sheet is the world, not the fleet board. CI run
    /// 171 photographed the consequence: the frame it saved as
    /// `LEASE-ATTEMPT-1` shows a lease that had plainly succeeded (cash
    /// $60.0M → $59.2M, "1 aircraft" on the briefing strip, the next move
    /// already advanced to "Open your first route") under a test that had
    /// just reported "No lease completed after four attempts".
    ///
    /// Neither proof is weaker than the other, and both are agreements rather
    /// than appearances: one reads the fleet board, the other reads the fleet
    /// count that `FleetSummary` puts on the map.
    enum LeaseProof {
        /// Opened from the Fleet board, which is behind the sheet.
        case fleetBoard
        /// Opened from the map home: the briefing strip reports the count.
        case mapHomeBriefing
        case routeAssignment
    }

    @discardableResult
    func leaseAnAircraft(proof: LeaseProof = .fleetBoard, model: String? = nil,
                         verifyCancellation: Bool = false) -> Bool {
        // Hide what the era cannot buy, so the first lease action on screen
        // belongs to an aircraft this airline is allowed to take.
        let eraFilter = app.switches["Hide what this era cannot buy"]
        let options = app.buttons["ae-market-options"]
        let openedOptions = !eraFilter.exists && options.isHittable
        if openedOptions { options.tap() }
        if eraFilter.waitForExistence(timeout: 5),
           eraFilter.value as? String == "0" {
            eraFilter.tap()
        }
        if openedOptions { options.tap() }

        let leaseQuery = app.buttons.matching(identifier: "ae-market-lease")
        let lease = model.map { leaseQuery.matching(NSPredicate(
            format: "label CONTAINS %@", $0)).firstMatch } ?? leaseQuery.firstMatch
        let market = app.staticTexts["Aircraft market"]
        let list = app.descendants(matching: .any)
            .matching(identifier: "ae-market-list").firstMatch
        guard require(list, "the aircraft market list") else { return false }
        let leaseDialogTitle = app.staticTexts["Lease?"]
        let fleetRow = app.descendants(matching: .any)
            .matching(identifier: "ae-fleet-row").firstMatch

        // Open is the list or the title: the iOS 27.1 SDK hides the title
        // while the list scrolls on iPhone Duo's short outer display.
        func marketOpen() -> Bool { list.exists || market.exists }

        // A fast application swipe can overshoot a virtualised row in a
        // nested sheet. Scroll within this market and require the entire
        // action to sit below its toolbar before resolving a tap position.
        func positionLease() -> Bool {
            for _ in 0..<24 {
                // The list, not the title, is what proves the sheet is open:
                // on iPhone Duo's short outer display the iOS 27.1 SDK hides
                // the sheet's navigation title while the list scrolls (CI run
                // 39133562645, "Sign the lease" on screen and hittable).
                guard list.exists else { return false }
                let bounds = list.frame.intersection(window)
                let titleBottom = market.exists ? market.frame.maxY + 12 : bounds.minY
                let top = max(bounds.minY, titleBottom)
                let viewport = CGRect(x: bounds.minX, y: top,
                    width: bounds.width, height: max(0, bounds.maxY - top - 20))
                guard viewport.height > 100 else { return false }
                if lease.exists {
                    let frame = lease.frame
                    if viewport.contains(frame), lease.isHittable,
                       waitUntilStill(lease) { return true }
                }
                let moveDown = lease.exists && lease.frame.midY < viewport.midY
                let startY = viewport.minY + viewport.height * (moveDown ? 0.4 : 0.7)
                let endY = viewport.minY + viewport.height * (moveDown ? 0.6 : 0.5)
                let origin = app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
                origin.withOffset(CGVector(dx: viewport.midX, dy: startY))
                    .press(forDuration: 0.05, thenDragTo:
                        origin.withOffset(CGVector(dx: viewport.midX, dy: endY)))
                Thread.sleep(forTimeInterval: 0.6)
            }
            return false
        }

        var cancellationChecked = !verifyCancellation
        for attempt in 1...(verifyCancellation ? 5 : 4) {
            guard positionLease() else {
                checkpoint("LEASE-NOT-VISIBLE")
                XCTFail("The lease action could not be positioned inside the market viewport")
                return false
            }
            if attempt == 1 { checkpoint("LEASE-BEFORE-TAP") }
            let frame = lease.frame
            print("LEASE-TAP frame=\(frame), list=\(list.frame), title=\(market.exists ? "\(market.frame)" : "hidden")")
            app.windows.firstMatch.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()

            if leaseDialogTitle.waitForExistence(timeout: 5) || leaseDialogTitle.exists {
                let confirm = app.buttons.matching(identifier: "ae-confirm-action").firstMatch
                guard require(confirm, "the lease confirmation") else { return false }
                let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    confirm.exists && confirm.isHittable
                }, object: nil)
                _ = XCTWaiter.wait(for: [ready], timeout: 8)
                guard confirm.exists, confirm.isHittable, waitUntilStill(confirm) else {
                    checkpoint("LEASE-CONFIRMATION-NOT-READY")
                    XCTFail("The lease confirmation did not settle into a hittable control")
                    return false
                }
                checkpoint("LEASE-CONFIRMATION")
                XCTAssertGreaterThanOrEqual(confirm.frame.height, 44)
                XCTAssertFalse(lease.isHittable, "The covered market must not accept another acquisition")
                if !cancellationChecked {
                    let cancel = app.buttons["ae-confirm-cancel"]
                    guard require(cancel, "Cancel in the lease confirmation") else { return false }
                    XCTAssertGreaterThanOrEqual(cancel.frame.height, 44)
                    cancel.tap()
                    guard leaseDialogTitle.waitForNonExistence(timeout: 8),
                          marketOpen(), lease.exists, lease.isEnabled else {
                        checkpoint("LEASE-CANCEL-FAILED")
                        XCTFail("Cancelling must return to the open market with its lease action enabled")
                        return false
                    }
                    checkpoint("LEASE-CANCELLED")
                    cancellationChecked = true
                    continue
                }
                confirm.tap()
                let closed = list.waitForNonExistence(timeout: 8)
                if (closed || !marketOpen()), leaseLanded(proof, fleetRow: fleetRow) {
                    return true
                }
                // Never resubmit a purchase after confirmation. A slow or
                // failed acquisition must fail with evidence, not buy twice.
                checkpoint("LEASE-CONFIRMED-WITHOUT-PROOF")
                XCTFail("The confirmed lease did not close the market and prove acquisition")
                return false
            }
            checkpoint("LEASE-ATTEMPT-\(attempt)")
            guard marketOpen() else {
                XCTFail("The market closed before a lease confirmation; no purchase was proven")
                return false
            }
            // Only opening the confirmation is retried. Dismiss a wrong
            // popover without confirming any transaction.
            if market.exists {
                market.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            }
        }
        XCTFail("The lease confirmation did not open after four visible, stationary taps")
        return false
    }

    /// Did the lease actually land? Asked of whichever surface can answer.
    private func leaseLanded(_ proof: LeaseProof, fleetRow: XCUIElement) -> Bool {
        switch proof {
        case .routeAssignment:
            return app.buttons["Unassign"].waitForExistence(timeout: 15)
        case .fleetBoard:
            return fleetRow.waitForExistence(timeout: 6)
        case .mapHomeBriefing:
            // The strip's accessibility value is the read model, read back:
            // "cash $59.2M, in the air 0, routes 0, aircraft 1". A fleet that
            // went up is the agreement; the wording around it is not.
            let strip = app.buttons["ae-home-briefing"]
            guard strip.waitForExistence(timeout: 10) else { return false }
            let deadline = Date().addingTimeInterval(8)
            repeat {
                if let value = strip.value as? String,
                   value.range(of: #"aircraft [1-9]"#,
                               options: .regularExpression) != nil {
                    return true
                }
                Thread.sleep(forTimeInterval: 0.5)
            } while Date() < deadline
            capture(Self.logPrefix + "LEASE-NOT-ON-THE-BRIEFING")
            return false
        }
    }

    /// Open a route from the empty routes board, taking the guided first
    /// suggestion. One implementation for every journey that needs a route,
    /// for the same reason `leaseAnAircraft` is: two copies drifted once
    /// already.
    @discardableResult
    func openARoute() -> Bool {
        guard openAirlineSection("Routes") else { return false }
        let openRoute = app.buttons["Open a route"]
        guard require(openRoute, "the route entry point on an empty board")
        else { return false }
        openRoute.tap()

        // The first *destination*, by its stable identifier. The previous
        // version tapped `app.cells.firstMatch`, which on this sheet is the
        // From picker: screenshots 05 and 06 of run 59 are pixel-identical,
        // because the tap selected nothing and the test then reached for a
        // button labelled "Open" that has never existed — the real label is
        // "Open this route". Neither miss failed anything until the final
        // assertion, which is what §17 calls manufactured sequence: action
        // and assertion with no causality between them.
        let destination = app.buttons
            .matching(identifier: "ae-route-destination").firstMatch
        guard require(destination, "a destination row in the route sheet")
        else { return false }
        destination.tap()

        // CAUSALITY: the commit bar only exists once a destination is
        // actually selected, so its appearance is proof the tap took.
        checkpoint("06-route-sheet-destination-picked")
        let open = app.buttons.matching(identifier: "ae-route-open").firstMatch
        guard require(open, "the commit bar after picking a destination",
                      timeout: 8) else { return false }
        if !open.isEnabled {
            capture(Self.logPrefix + "ROUTE-OPEN-BLOCKED")
            XCTFail("""
                "Open this route" is disabled for the top-ranked suggestion. \
                The sheet prints Core's reason above the button — the \
                screenshot carries it. The guided first-route path does not \
                connect, which is a product finding, not a test failure.
                """)
            return false
        }
        open.tap()
        finishRouteSetup()

        // AGREEMENT: opening a route must put one on the board.
        let emptyRoutes = app.staticTexts["No routes yet"]
        if !emptyRoutes.waitForExistence(timeout: 8) { return true }
        capture(Self.logPrefix + "ROUTE-DID-NOT-OPEN")
        XCTFail("""
            The routes board still reports "No routes yet" after Open was \
            tapped. The sheet may have dismissed without the command being \
            accepted. Screenshot attached.
            """)
        return false
    }

    /// Open a route to a named city through the route sheet's own search.
    ///
    /// Shared rather than private to one journey: three tests now need a
    /// route that exists, and `assignFirstAircraft` next door is one
    /// implementation for exactly the reason two copies of this would drift.
    func openRouteBySearch(city: String, code: String) -> Bool {
        guard openAirlineSection("Routes") else { return false }
        let openRoute = app.buttons["Open a route"]
        guard require(openRoute, "the route entry point on an empty board") else { return false }
        openRoute.tap()
        let search = app.searchFields.firstMatch
        guard search.waitForExistence(timeout: 8) else {
            capture(Self.logPrefix + "NO-ROUTE-SEARCH")
            XCTFail("The route sheet's search field never appeared.")
            return false
        }
        search.tap()
        search.typeText(city)
        Thread.sleep(forTimeInterval: 1)
        let row = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@", "ae-route-destination", code)).firstMatch
        guard row.waitForExistence(timeout: 8) else {
            capture(Self.logPrefix + "NO-\(code)-ROW")
            XCTFail("Searching the route sheet for \(city) produced no \(code) row.")
            return false
        }
        row.tap()
        let open = app.buttons.matching(identifier: "ae-route-open").firstMatch
        guard require(open, "the commit bar after picking \(city)", timeout: 8) else { return false }
        open.tap()
        finishRouteSetup()
        Thread.sleep(forTimeInterval: 1)
        return true
    }


    /// Creation continues to the live route, ready for assignment or shopping.
    func finishRouteSetup() {
        let done = app.buttons["ae-route-setup-done"]
        guard require(done, "the newly created route's setup screen", timeout: 15) else { return }
        checkpoint("SMART-route-created-ready-for-aircraft")
        done.tap()
    }

    /// Assign the fleet's aircraft to the board's first route, and prove the
    /// assignment took. One implementation for both journeys that need a
    /// working schedule (the flight test and the month-end test), for the
    /// same reason `leaseAnAircraft` is one: two copies drifted once already.
    @discardableResult
    func assignFirstAircraft() -> Bool {
        // Into the route's own screen, where the assignment lives. By
        // identifier: the board's first cell is the network summary, which
        // navigates nowhere.
        let routeRow = app.descendants(matching: .any)
            .matching(identifier: "ae-route-row").firstMatch
        guard require(routeRow, "the new route on the board") else { return false }
        let assign = app.buttons["Assign an aircraft"]
        // A synthetic tap on a List row can no-op while the board is still
        // settling — run 98 photographed the board, unchanged, where the
        // route detail should have been, and reported it as "no assignable
        // aircraft" (the same tap-that-did-nothing family as the lease
        // mis-hits). Verify arrival by the detail's own controls and try
        // again rather than blaming the fleet for a tap that never landed.
        for attempt in 1...3 {
            guard !assign.exists, !app.buttons["Unassign"].exists else { break }
            routeRow.tap()
            if assign.waitForExistence(timeout: 6)
                || app.buttons["Unassign"].exists { break }
            capture(Self.logPrefix + "ROUTE-ROW-TAP-\(attempt)")
            Thread.sleep(forTimeInterval: 1)
        }

        guard assign.waitForExistence(timeout: 10) else {
            // Not a silent skip. If no aircraft can fly this route the
            // assignment card says why, and that reason is the finding.
            capture(Self.logPrefix + "NO-ASSIGNABLE-AIRCRAFT")
            XCTFail("""
                No aircraft could be assigned to the route just opened. The \
                leased aircraft cannot fly it — most likely range — which \
                means the guided path a new player is offered (lease the \
                first aircraft, open the first suggested route) does not \
                connect. Screenshot attached.
                """)
            return false
        }
        assign.tap()
        // The menu lists one row per eligible aircraft, labelled
        // "<type> at <airport>". Matched on that shape rather than
        // `element(boundBy: 0)`, which is whatever button the accessibility
        // tree happens to order first — the back button, on this screen.
        let candidate = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", " at ")).firstMatch
        if candidate.waitForExistence(timeout: 5) { candidate.tap() }

        // CAUSALITY: an assignment that took shows the aircraft on the route
        // with an Unassign action. Without this, everything after would poll
        // an empty schedule and blame the wrong layer.
        let unassign = app.buttons["Unassign"]
        guard unassign.waitForExistence(timeout: 10) else {
            XCTFail("""
                No Unassign action appeared after picking an aircraft from \
                the assignment menu — the command did not take, or the \
                screen did not refresh.
                """)
            return false
        }
        return true
    }

    /// Walk the routes board and put an aircraft on every route that lacks
    /// one. The campaign opens routes faster than one at a time, and "the
    /// first row" stops meaning "the new route" the moment there are three.
    /// The number of routes still without an aircraft after the walk. Zero
    /// is the only healthy answer for a campaign: a route nothing flies
    /// earns nothing, and so can never count toward the era gate's "routes
    /// that made money last month".
    ///
    /// Run 102 reached March with three routes, two aircraft flying and the
    /// gate stuck at "2 of 3" — and this helper, which had returned `true`,
    /// was the reason nobody could say which of the two silent skips below
    /// had happened. Both now leave a frame behind.
    @discardableResult
    func assignAllBareRoutes() -> Int {
        let rows = app.descendants(matching: .any)
            .matching(identifier: "ae-route-row")
        guard rows.firstMatch.waitForExistence(timeout: 8) else { return -1 }
        let count = min(rows.count, 6)
        var bare = 0
        for index in 0..<count {
            let row = rows.element(boundBy: index)
            guard row.exists else { continue }
            let assign = app.buttons["Assign an aircraft"]
            let unassign = app.buttons["Unassign"]

            // A row tap that lands on stale geometry no-ops silently; the
            // board simply stays on screen. Retry, exactly as the first
            // assignment does, and photograph each miss.
            //
            // Every retry re-checks that the *board* is what we are looking
            // at. Run 103 crashed here on a second tap issued from a route
            // detail that had simply arrived slower than the five seconds
            // allowed: `row` no longer matched anything, and XCUITest turns
            // that into a hard failure rather than a miss.
            var arrived = false
            for attempt in 1...3 {
                if arrivedAtRouteDetail(assign, unassign, timeout: 0.5) {
                    arrived = true
                    break
                }
                guard row.exists else {
                    checkpoint("BARE-ROW-GONE-\(index)-\(attempt)")
                    break
                }
                row.tap()
                if arrivedAtRouteDetail(assign, unassign, timeout: 8) {
                    arrived = true
                    break
                }
                checkpoint("BARE-ROW-TAP-\(index)-\(attempt)")
                // Jiggle for fresh geometry — but only if the board is
                // still in front of us; a swipe on a detail screen is just
                // vandalism.
                if row.exists {
                    app.swipeUp()
                    app.swipeDown()
                }
                Thread.sleep(forTimeInterval: 0.5)
            }
            guard arrived else {
                bare += 1
                // Leave whatever screen the misses landed on, so the next
                // row starts from the board.
                if !row.exists, backButton.exists {
                    backButton.tap()
                    Thread.sleep(forTimeInterval: 0.5)
                }
                continue
            }

            if !unassign.exists {
                if assign.exists {
                    assign.tap()
                    let candidate = app.buttons.matching(
                        NSPredicate(format: "label CONTAINS %@", " at ")).firstMatch
                    if candidate.waitForExistence(timeout: 5) { candidate.tap() }
                } else {
                    // No assignment menu at all: the route detail is saying
                    // no aircraft the airline owns can fly this pair today.
                    // That is the game answering, not a tap missing.
                    checkpoint("BARE-ROUTE-NO-CANDIDATE-\(index)")
                }
                if !unassign.waitForExistence(timeout: 8) { bare += 1 }
            }
            backButton.tap()
            Thread.sleep(forTimeInterval: 0.5)
        }
        return bare
    }

    /// Tap an element once it is genuinely hittable, falling back to a
    /// coordinate tap at its centre.
    ///
    /// A control can exist, be on screen, and still refuse a tap while a
    /// sheet is finishing its dismissal or a scroll is settling — run 99's
    /// campaign failed on a Next Moves suggestion sitting at a perfectly
    /// good frame, moments after the market sheet closed over it. Waiting
    /// for hittability is the honest fix; the coordinate tap is the same
    /// last resort the lease helper uses.
    ///
    /// **Giving up is a failure, recorded here** (audit CI-02), with a
    /// screenshot, the way `require` does it. Callers write
    /// `guard tapWhenReady(x) else { return }`, and a bare `false` ended
    /// those tests green with the rest of their assertions unrun — a Pro row
    /// left under a sheet passed the paywall test on its storefront checks
    /// alone. Pass `required: false` only where the element may legitimately
    /// be absent and the caller carries on without it.
    @discardableResult
    func tapWhenReady(_ element: XCUIElement, timeout: TimeInterval = 10,
                      required: Bool = true,
                      file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard element.waitForExistence(timeout: timeout) else {
            if required {
                gaveUpTapping("NOT-FOUND", "never appeared within \(Int(timeout)) s",
                              file: file, line: line)
            }
            return false
        }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline, !element.isHittable {
            Thread.sleep(forTimeInterval: 0.5)
        }
        // An element can exist underneath a sheet. Never send a coordinate
        // tap through it: that can activate an unrelated foreground action.
        guard element.isHittable else {
            if required {
                gaveUpTapping("NOT-HITTABLE",
                              "exists but never became hittable within \(Int(timeout)) s (covered by a sheet?)",
                              file: file, line: line)
            }
            return false
        }
        element.tap()
        return true
    }

    /// The failure half of `tapWhenReady`. The screenshot is named after the
    /// call site rather than the element: reading an element's label after it
    /// failed to resolve would itself raise.
    private func gaveUpTapping(_ kind: String, _ reason: String,
                               file: StaticString, line: UInt) {
        let source = ((String(describing: file) as NSString).lastPathComponent as NSString)
            .deletingPathExtension
        let site = "\(source):\(line)"
        // No colon in the attachment name: the CI exporters turn names into
        // file names.
        capture(Self.logPrefix + "\(kind)-\(source)-\(line)")
        XCTFail("tapWhenReady at \(site): the element \(reason). Screenshot attached.",
                file: file, line: line)
    }

    /// Reach the aircraft market from the Fleet section, whatever the fleet
    /// looks like.
    ///
    /// "Browse the market" is the *empty state's* call to action and stops
    /// existing the moment the airline owns an aircraft; from then on the
    /// market is the toolbar's "Acquire". Run 98's campaign failed asking
    /// for the empty state's button after its first lease.
    @discardableResult
    func openAircraftMarket() -> Bool {
        guard openAirlineSection("Fleet") else { return false }
        let browse = app.buttons["Browse the market"]
        let acquire = app.buttons["Acquire"]
        if browse.waitForExistence(timeout: 4), browse.isHittable {
            browse.tap()
        } else if acquire.waitForExistence(timeout: 6) {
            acquire.tap()
        } else {
            capture(Self.logPrefix + "NO-MARKET-ENTRY")
            XCTFail("Neither the empty state's \"Browse the market\" nor the toolbar's \"Acquire\" was available on the Fleet section.")
            return false
        }
        // A missing market is a failure, not a quiet `false`: every caller
        // writes `guard openAircraftMarket() else { return }` (audit CI-02).
        guard app.staticTexts["Aircraft market"].waitForExistence(timeout: 8) else {
            capture(Self.logPrefix + "MARKET-DID-NOT-OPEN")
            XCTFail("The aircraft market did not open from the Fleet section. Screenshot attached.")
            return false
        }
        return true
    }

    /// Open a section of the Airline tab (Routes or Fleet), popping whatever
    /// is pushed on top of it first.
    ///
    /// A journey that assigns an aircraft leaves the tab on a *route detail*
    /// — `assignFirstAircraft` pushes into it and stays, deliberately, so the
    /// flight journey can photograph the assignment. Run 97 then came back to
    /// the Airline tab three sunrise-weeks later and tapped "Fleet" into a
    /// screen that has no segmented picker at all. Popping first makes the
    /// section reachable from wherever the tab was left.
    @discardableResult
    func openAirlineSection(_ name: String) -> Bool {
        openTab("Airline")
        let segment = app.buttons[name]
        func selectSection() -> Bool {
            for attempt in 1...2 {
                if segment.isSelected { return true }
                guard segment.isHittable, waitUntilStill(segment) else {
                    checkpoint("SECTION-NOT-READY-\(name)")
                    XCTFail("The \(name) segment did not settle into a hittable control.")
                    return false
                }
                segment.tap()
                let selected = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    segment.exists && segment.isSelected
                }, object: nil)
                if XCTWaiter.wait(for: [selected], timeout: 10) == .completed { return true }
                checkpoint("SECTION-\(name)-ATTEMPT-\(attempt)")
            }
            XCTFail("The \(name) section did not become selected after two idempotent attempts.")
            return false
        }
        for _ in 0..<3 {
            if segment.exists, segment.isHittable { return selectSection() }
            let back = backButton
            guard back.exists, back.isHittable else { break }
            back.tap()
            Thread.sleep(forTimeInterval: 0.6)
        }
        if segment.waitForExistence(timeout: 5), segment.isHittable {
            return selectSection()
        }
        capture(Self.logPrefix + "NO-AIRLINE-SECTION-\(name)")
        XCTFail("The Airline tab's \(name) segment never appeared, even after popping the screens above it.")
        return false
    }

    /// Tap the sunrise control until Home's date begins with `datePrefix`
    /// (e.g. "2030-02"). Each tap simulates a full game day synchronously;
    /// the loop exits on the calendar, never on elapsed time.

    /// The sunrise control, matched as *a* button with that label rather than
    /// as the only one.
    ///
    /// AE-048 made the briefing a sheet over the map, and both surfaces carry
    /// a `SpeedControl` — so with the briefing up there can be two buttons
    /// labelled "Advance to next morning" in the tree (iOS usually hides the
    /// presenter behind a full-height sheet, but "usually" is not a contract,
    /// and `app.buttons[label]` raises on multiple matches rather than
    /// picking one).
    ///
    /// **`element(boundBy: 0)`, not `firstMatch`.** The first version of this
    /// used `firstMatch`, whose whole purpose is to resolve without waiting
    /// for the query — and this control is tapped in tight loops of tens to
    /// hundreds of taps while the app simulates a game day per tap. Run 172
    /// lost both long journeys to advances that ran to their cap without
    /// arriving: the New York journey could not reach March 2031 and the
    /// Munich one could not reach April 3, both having been green at run 135.
    /// Indexing waits for the query the way a plain subscript does, and keeps
    /// the ambiguity safety the subscript lacks.
    private func labelledButton(_ label: String) -> XCUIElement {
        let matches = app.buttons.matching(NSPredicate(format: "label == %@", label))
        return matches.allElementsBoundByIndex.first(where: { $0.isHittable })
            ?? matches.element(boundBy: 0)
    }

    @discardableResult
    func advanceMornings(until datePrefix: String, cap: Int = 35) -> Bool {
        dismissOptionalFreeOffer()
        openTabIfNeeded("Home")
        let sunrise = labelledButton("Advance to next morning")
        guard sunrise.waitForExistence(timeout: 8) else { return false }
        let arrived = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@", datePrefix)).firstMatch

        // The weeks first, counted once. Reading the date on every
        // iteration would put an accessibility query between every tap,
        // which is the cost this is here to remove; and `(days - 1) / 7`
        // always stops at least a day short, so the day-by-day approach
        // below — the part the journeys' caps were written for — is intact
        // and no journey can land past the date it asked for.
        // Weeks first, and **re-read the date each time** rather than
        // computing a count and trusting every tap to land.
        //
        // The count was computed once and fired blind: `for _ in 0..<weeks`.
        // A tap that does not register is invisible to that loop, and 57 of
        // them — which is what a year-long advance needs — is a lot of
        // chances to lose one. Run 172 and run 173 both left the New York
        // journey short of March 2031 by exactly this route, while the Munich
        // journey's four week-taps arrived. One accessibility query per tap
        // is the price of a loop that cannot silently under-advance; if the
        // clock genuinely stops moving the guard still ends it, and the
        // caller's assertion still fails with the same message.
        let week = labelledButton("Advance seven mornings")
        if week.exists, let target = Self.earliestDate(matching: datePrefix) {
            var weekTaps = 0
            // Stops a fortnight short, not a week. The date is read from the
            // screen, so it can lag the tap that has just been dispatched; a
            // one-tap-stale read at a seven-day threshold can step *past* the
            // target, and `arrived` matches a date prefix, so overshooting
            // never arrives. Two weeks of margin costs a few day-taps and
            // cannot overshoot.
            while !arrived.exists, weekTaps < 90,
                  let today = currentHomeDate(),
                  Self.days(from: today, to: target) > 14 {
                guard advanceAndWait("Advance seven mornings", from: today, days: 7) else { return false }
                weekTaps += 1
            }
        }

        var taps = 0
        while taps < cap, !arrived.exists {
            guard let today = currentHomeDate() else { return false }
            guard advanceAndWait("Advance to next morning", from: today, days: 1) else { return false }
            taps += 1
        }
        return arrived.exists
    }

    /// UI idleness does not mean the actor's asynchronous simulation task
    /// has published its result. Wait for the requested calendar movement
    /// before another tap, so advances cannot pile up and skip the target.
    private func advanceAndWait(_ label: String, from previous: DateComponents,
                                days: Int) -> Bool {
        dismissOptionalFreeOffer()
        _ = dismissSimulatorSetupBanner()
        // SwiftUI replaces accessibility nodes as the world and milestone
        // overlays update. Resolve the visible control for each interaction.
        // Wait for the control rather than reading it once. Right after a
        // seven-morning advance the clock can still be finishing it, and the
        // control is not tappable for that moment. On the slower Xcode 27.1
        // runner the single read landed inside that window and the journey
        // stopped a day into February (HorizonArrivalUITests, PR #59).
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { [weak self] _, _ in
            guard let self else { return false }
            self.dismissOptionalFreeOffer()
            let candidate = self.labelledButton(label)
            return candidate.exists && candidate.isEnabled && candidate.isHittable
        }, object: nil)
        let button = labelledButton(label)
        guard XCTWaiter.wait(for: [ready], timeout: 15) == .completed,
              waitUntilStill(button) else {
            checkpoint("TIME-control-not-ready")
            return false
        }
        let requests = manualAdvanceRequestCount()
        // The header is stationary. Use its freshly resolved centre rather
        // than retaining an accessibility hit point across world updates.
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        var interrupted = false
        var retryAfter: Date?
        let moved = XCTNSPredicateExpectation(predicate: NSPredicate { [weak self] _, _ in
            guard let self else { return false }
            self.dismissOptionalFreeOffer()
            if let current = self.currentHomeDate(), Self.days(from: previous, to: current) >= days {
                return true
            }
            if let deadline = retryAfter, Date() >= deadline {
                retryAfter = nil
                // Never double-submit a slow simulation request. Retry only
                // a known OS interruption whose tap did not reach the app.
                if let requests, self.manualAdvanceRequestCount() == requests {
                    self.labelledButton(label).tap()
                }
            } else if !interrupted, self.dismissSimulatorSetupBanner() {
                interrupted = true
                retryAfter = Date().addingTimeInterval(2)
            }
            return false
        }, object: nil)
        if XCTWaiter.wait(for: [moved], timeout: 60) == .completed { return true }
        // A query that straddles the waiter's deadline can return after the
        // waiter has timed out. Reconcile once without sending another tap.
        if let current = currentHomeDate(), Self.days(from: previous, to: current) >= days {
            return true
        }
        print("TIME advance failed: requested \(days) days; acknowledgements \(String(describing: requests)) -> \(String(describing: manualAdvanceRequestCount())); system interruption \(interrupted)")
        print("TIME control: \(labelledButton(label).debugDescription)")
        checkpoint("TIME-advance-did-not-complete")
        return false
    }

    private func manualAdvanceRequestCount() -> Int? {
        let probe = app.descendants(matching: .any)["ae-time-advance-requests"]
        guard probe.exists, let value = probe.value as? String else { return nil }
        return Int(value)
    }

    /// Exercise declining the genuine first-flight offer in free journeys.
    /// No entitlement is granted and the offer's production policy stays active.
    func dismissOptionalFreeOffer() {
        guard app.launchArguments.contains("-AEUITestFree"),
              app.buttons["ae-paywall-buy"].exists,
              app.buttons["Close"].firstMatch.isHittable else { return }
        checkpoint("FREE-first-flight-offer")
        app.buttons["Close"].firstMatch.tap()
    }

    @discardableResult
    private func dismissSimulatorSetupBanner() -> Bool {
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = springboard.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@", "Ready for Apple Intelligence")).firstMatch
        guard banner.exists else { return false }
        checkpoint("SYSTEM-Apple-Intelligence-banner")
        banner.swipeUp()
        return true
    }

    /// The date Home shows, read back from the header ("2030-02-09").
    private func currentHomeDate() -> DateComponents? {
        let header = app.staticTexts.matching(NSPredicate(
            format: "label MATCHES %@", "^[0-9]{4}-[0-9]{2}-[0-9]{2}.*")).firstMatch
        guard header.exists else { return nil }
        return Self.date(from: String(header.label.prefix(10)))
    }

    /// "2030-02-09" → components; nil for anything else.
    static func date(from text: String) -> DateComponents? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return DateComponents(year: parts[0], month: parts[1], day: parts[2])
    }

    /// The first calendar day a Home date could start with the prefix the
    /// journeys pass: "2030-02" is 1 February, "2030-01-2" is 20 January,
    /// "2030-03-04" is itself.
    static func earliestDate(matching prefix: String) -> DateComponents? {
        let parts = prefix.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard let year = parts.first.flatMap({ Int($0) }), parts.count <= 3 else { return nil }
        func earliest(_ text: String?, width: Int, floor: Int) -> Int? {
            guard let text, !text.isEmpty else { return floor }
            guard text.count <= width, let value = Int(text.padding(toLength: width, withPad: "0", startingAt: 0)) else { return nil }
            return max(floor, value)
        }
        guard let month = earliest(parts.count > 1 ? parts[1] : nil, width: 2, floor: 1),
              let day = earliest(parts.count > 2 ? parts[2] : nil, width: 2, floor: 1) else { return nil }
        return DateComponents(year: year, month: month, day: day)
    }

    /// Whole days from one calendar date to another (the game calendar is
    /// Gregorian, no daylight saving).
    static func days(from a: DateComponents, to b: DateComponents) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let da = calendar.date(from: a), let db = calendar.date(from: b) else { return 0 }
        return calendar.dateComponents([.day], from: da, to: db).day ?? 0
    }

    /// Whether a route detail is in front of us — it offers either an
    /// assignment menu or an Unassign action, and which of the two appears
    /// first is a race, so wait on both together.
    private func arrivedAtRouteDetail(_ assign: XCUIElement,
                                      _ unassign: XCUIElement,
                                      timeout: TimeInterval) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if assign.exists || unassign.exists { return true }
            Thread.sleep(forTimeInterval: 0.25)
        } while Date() < deadline
        return false
    }

    /// Advance one morning at a time, stopping the day a given phrase shows
    /// up on Home.
    ///
    /// The Home feed keeps the last **14 events**, not the last 14 days, so
    /// a moment like "Mission complete!" has rolled off long before the
    /// journey next looks at Home — run 102 photographed 20 January and saw
    /// only the mission's *absence*. Catching it means looking every
    /// morning, which is also how a player would meet it.
    @discardableResult
    func advanceMorningsUntilHomeSays(_ phrase: String, cap: Int) -> Bool {
        // The feed moved into the briefing with the rest of the dashboard
        // (AE-048), and the briefing's toolbar carries the same sunrise
        // control the map's does — so the whole loop runs inside it, and the
        // caller gets the tab bar back at the end.
        guard openBriefing() else { return false }
        let sunrise = labelledButton("Advance to next morning")
        guard sunrise.waitForExistence(timeout: 8) else {
            closeBriefing()
            return false
        }
        let line = app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@", phrase)).firstMatch
        for _ in 0..<cap {
            if line.exists { return true }
            sunrise.tap()
        }
        let found = line.exists
        if !found { closeBriefing() }
        return found
    }

    private func openTabIfNeeded(_ title: String) {
        if labelledButton("Advance to next morning").exists { return }
        openTab(title)
    }

    /// Open the Progression screen from the World hub. The hub's cards are
    /// NavigationLinks whose accessibility label is the *whole card* —
    /// title, badge and subtitle combined — so run 96's exact-label
    /// `buttons["Progression"]` matched nothing while the card sat on
    /// screen. Matched by prefix, with the bare title text as fallback.
    @discardableResult
    func openProgression() -> Bool {
        openTab("World")
        let card = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Progression")).firstMatch
        if card.waitForExistence(timeout: 8) {
            card.tap()
        } else if app.staticTexts["Progression"].waitForExistence(timeout: 4) {
            app.staticTexts["Progression"].tap()
        } else {
            capture(Self.logPrefix + "NO-PROGRESSION-CARD")
            XCTFail("The World hub shows no Progression card in any shape.")
            return false
        }
        return app.staticTexts["ae-progression-era"].waitForExistence(timeout: 8)
    }

    // MARK: The journey's shared opening

    /// The control that opens a top-level section, wherever this width class
    /// put it.
    ///
    /// Compact width renders the shell's `TabView` as a tab bar; regular
    /// width renders it as a **sidebar**, and `app.tabBars` matches nothing
    /// at all — which is how the first iPad run in this project's history
    /// (run 60) failed both its tests with "the tab bar after founding never
    /// appeared" over a screenshot showing a perfectly healthy shell. The
    /// fallback is scoped as a plain button lookup because the sidebar rows
    /// expose themselves as buttons named by their tab title.
    /// The control that opens `title`'s section in the current snapshot, or
    /// nil if none of its shapes exist yet.
    ///
    /// Run 62 taught the second lesson here: the iPad's sidebar rows are not
    /// `buttons` either — a frame showing a perfectly healthy sidebar failed
    /// "the Home tab never appeared" because only bar-buttons and plain
    /// buttons were tried. Sidebar rows surface as cells (with the title as
    /// a static text), so the ladder now walks tab bar → button → cell →
    /// bare static text, and callers poll rather than binding to whichever
    /// rung happened to be empty at first evaluation.
    ///
    /// From iOS 18 the iPad shell is one sidebar-adaptable `TabView`
    /// (SHELL-07). Its floating tab bar at the top is not a `tabBars`
    /// element: the tabs are a group of plain buttons named by their title,
    /// which the second rung finds; with the sidebar out they are the cells
    /// of the third rung, as before. `openTab` reads `isSelected` from
    /// whichever it got.
    func tabButton(_ title: String) -> XCUIElement? {
        // While a tab switch animates, the bar can report the same button
        // twice. An unqualified query then fails "multiple matching
        // elements" (PR #60), and `firstMatch` can pick the copy that is not
        // hittable, so the tab never "settles" (PR #61). Prefer the copy a
        // finger could actually reach.
        //
        // Each query here is a full snapshot of the app, and `waitForTab`
        // polls this ladder twice a second. On iOS 27 a snapshot late in a
        // journey takes seconds, so the old `count > 1` pre-check (one
        // snapshot) plus `allElementsBoundByIndex` (one per copy) on every
        // poll ran XCTest into "Timed out while evaluating UI query" across
        // the campaign, arrival, map home and store shards (PR #59). The
        // common case now costs one snapshot: the first bar match, returned
        // when it is hittable. Only a non-hittable first copy pays for the
        // full list.
        let barMatches = app.tabBars.buttons.matching(NSPredicate(
            format: "label == %@ OR identifier == %@", title, title))
        let firstBar = barMatches.firstMatch
        if firstBar.exists {
            if firstBar.isHittable { return firstBar }
            if let reachable = barMatches.allElementsBoundByIndex.first(where: {
                $0.exists && $0.isHittable
            }) {
                return reachable
            }
            return firstBar
        }
        let candidates = [
            app.buttons[title].firstMatch,
            app.cells.containing(.staticText, identifier: title).firstMatch,
            app.staticTexts[title].firstMatch,
        ]
        for candidate in candidates where candidate.exists { return candidate }
        return nil
    }

    /// Poll for the section control across all its shapes.
    func waitForTab(_ title: String, timeout: TimeInterval) -> XCUIElement? {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let found = tabButton(title) { return found }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < deadline
        return nil
    }

    /// Setup controls must be inside the scroll viewport before tapping.
    /// Existence alone includes rows below the pinned founding action.
    @discardableResult
    func revealMenuControl(_ element: XCUIElement, _ what: String) -> Bool {
        let scroll = app.scrollViews.firstMatch
        guard require(scroll, "the menu scroll view") else { return false }
        for _ in 0..<10 {
            let viewport = scroll.frame.intersection(app.frame)
            let found = app.buttons["Found Skyline Air"]
            let bottom = found.exists ? min(viewport.maxY, found.frame.minY) - 12 : viewport.maxY - 12
            let top = viewport.minY + 8
            let frame = element.exists ? element.frame : .zero
            if !frame.isEmpty, frame.minY >= top, frame.maxY <= bottom, element.isHittable {
                let settled = waitUntilStill(element)
                XCTAssertTrue(settled, "\(what) must stop scrolling before interaction")
                return settled
            }
            let upward = frame.isEmpty || frame.minY >= top
            let startY = top + (bottom - top) * (upward ? 0.8 : 0.25)
            let endY = top + (bottom - top) * (upward ? 0.25 : 0.8)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: viewport.midX, dy: startY))
                .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: viewport.midX, dy: endY)))
        }
        checkpoint("MENU-control-not-visible-\(what)")
        XCTFail("\(what) did not become visible above the founding footer")
        return false
    }

    @discardableResult
    func foundAirline(seed: String? = nil, home: (code: String, city: String)? = nil) -> Bool {
        // Ask the cheap question first. A relaunch inside one test may come
        // back to a shell that is already playing, and that is a success —
        // but `waitForTab` asks four accessibility queries per poll, and on
        // the founding screen's hierarchy run 127 spent forty-one seconds
        // on the first poll alone (the cell query twelve seconds, the
        // static-text query twelve more) before concluding what one query
        // for the new-game screen's own button answers immediately.
        let newAirline = app.buttons["ae-menu-new-airline"]
        if newAirline.waitForExistence(timeout: 3) {
            guard revealMenuControl(newAirline, "the new airline action"), tapWhenReady(newAirline) else { return false }
        }
        let found = app.buttons["Found Skyline Air"]
        if !found.waitForExistence(timeout: 15) {
            if waitForTab("Home", timeout: 3) != nil { return true }
            // A cold simulator can drop the first tap (release run
            // 38104614398: a 62 s launch, then the menu still showing): if
            // the menu is still there, press the action once more.
            if newAirline.exists, newAirline.isHittable {
                newAirline.tap()
            }
            guard require(found, "the Found button on the new-game screen") else {
                return false
            }
        }
        // The campaign journey founds a *specific* world: the seed field is
        // a product feature ("share one for a challenge run"), and the same
        // seed is pinned by the Core twin (FirstEraCampaignTests), so the
        // simulator walks the world Linux already proved.
        if let seed {
            let advanced = app.buttons["Advanced options & backups"]
            guard revealMenuControl(advanced, "advanced setup options") else { return false }
            advanced.tap()
            let disclosure = app.buttons["World seed"]
            guard require(disclosure, "World seed", timeout: 8),
                  revealMenuControl(disclosure, "World seed") else { return false }
            disclosure.tap()
            let field = app.textFields["Seed number"]
            guard require(field, "the expanded seed field", timeout: 8),
                  revealMenuControl(field, "the seed field") else { return false }
            // The tap can land before the field takes focus on a busy
            // runner, and typeText then fails outright ("Neither element nor
            // any descendant has keyboard focus", PR #62). Tap until it has
            // focus, a few times at most.
            for _ in 0..<3 {
                field.tap()
                if Self.hasKeyboardFocus(field, timeout: 3) { break }
            }
            field.typeText(seed)
            // A starved simulator can drop a keystroke ("2039" read back as
            // "203", PR #61). Clear and type once more before judging: the
            // assertion is about the seed the game uses, not the keyboard.
            if field.value as? String != seed {
                let typed = (field.value as? String)?.count ?? 0
                field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue,
                                      count: typed + 2))
                field.typeText(seed)
            }
            XCTAssertEqual(field.value as? String, seed, "The campaign must use the requested seed")
            guard revealMenuControl(disclosure, "the expanded World seed control") else { return false }
            disclosure.tap()
            Thread.sleep(forTimeInterval: 0.5)
        }
        // A home beyond the curated three: the "Somewhere else" card opens
        // the whole-world picker (UI-025). AE-038's world-initiated rival
        // lives in New York, which no curated start offers.
        if let home {
            let anywhere = app.buttons.matching(NSPredicate(
                format: "label CONTAINS %@", "Somewhere else")).firstMatch
            guard revealMenuControl(anywhere, "the Somewhere-else home card") else { return false }
            anywhere.tap()
            let search = app.searchFields.firstMatch
            guard require(search, "the home picker's search field", timeout: 8) else { return false }
            search.tap()
            search.typeText(home.code)
            let row = app.buttons.matching(NSPredicate(
                format: "label CONTAINS %@ AND label CONTAINS %@", home.code, home.city)).firstMatch
            guard require(row, "the \(home.code) row in the home picker", timeout: 8) else { return false }
            row.tap()
            // The choice card is one button whose label is its whole text,
            // so the city may be a button label rather than a static text.
            let chosen = app.descendants(matching: .any).matching(NSPredicate(
                format: "label CONTAINS %@ AND label CONTAINS %@", home.city, home.code)).firstMatch
            if !chosen.waitForExistence(timeout: 6) {
                capture(Self.logPrefix + "HOME-NOT-CHOSEN-\(home.code)")
                XCTFail("Picking \(home.code) did not put \(home.city) on the home card.")
                return false
            }
        }
        found.tap()
        if waitForTab("Home", timeout: 25) != nil { return true }
        capture(Self.logPrefix + "MISSING-the shell after founding")
        XCTFail("No Home control (tab bar, button, sidebar cell or text) appeared after founding. Screenshot attached.")
        return false
    }

    /// Whether `element` holds keyboard focus within `timeout` seconds.
    static func hasKeyboardFocus(_ element: XCUIElement, timeout: TimeInterval) -> Bool {
        let focused = NSPredicate(format: "hasKeyboardFocus == true")
        let expectation = XCTNSPredicateExpectation(predicate: focused, object: element)
        return XCTWaiter().wait(for: [expectation], timeout: timeout) == .completed
    }

    /// Switch to a tab by its title.
    ///
    /// Closes the briefing first if it is up. AE-048 made Home the world map
    /// and the dashboard a sheet over it, and a sheet swallows every tap
    /// aimed at the tab bar underneath — so a journey that reads the feed and
    /// then asks for the World hub would tap into the sheet's own scroll view
    /// and fail on a screen that is perfectly healthy.
    func openTab(_ title: String) {
        guard closeBriefing() else { return }
        guard waitForTab(title, timeout: 15) != nil else {
            capture(Self.logPrefix + "MISSING-the \(title) tab")
            XCTFail("The \(title) tab never appeared in any shape. Screenshot attached.")
            return
        }
        for attempt in 1...2 {
            guard let target = tabButton(title) else { break }
            if target.isSelected { return }
            guard target.isHittable, waitUntilStill(target),
                  let current = tabButton(title), current.isHittable else {
                checkpoint("TAB-NOT-HITTABLE-\(title)")
                XCTFail("The \(title) tab did not settle into a hittable control.")
                return
            }
            // A sheet can finish dismissing while XCTest resolves a tap.
            // Confirm selection before returning; retry only this idempotent
            // navigation action, never the purchase/route command before it.
            current.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
            let selected = XCTNSPredicateExpectation(predicate: NSPredicate { [self] _, _ in
                tabButton(title)?.isSelected == true
            }, object: nil)
            if XCTWaiter.wait(for: [selected], timeout: 10) == .completed { return }
            if tabButton(title)?.isSelected == true { return }
            checkpoint("TAB-\(title)-ATTEMPT-\(attempt)")
        }
        XCTFail("The \(title) tab did not become selected after two navigation attempts.")
    }

    // MARK: The briefing (AE-048)

    /// Whether the briefing sheet is currently in front of the map.
    var briefingIsOpen: Bool {
        app.buttons["ae-briefing-close"].exists
    }

    /// Raise the briefing — the dashboard, over the world.
    ///
    /// Everything that used to be the Home tab is behind this one control:
    /// the onboarding checklist, Next Moves, rival pressure, the stat grid,
    /// the digest, the calendar, the operations feed and Settings. A journey
    /// that wants any of them opens this first.
    @discardableResult
    func openBriefing() -> Bool {
        if briefingIsOpen { return true }
        openTab("Home")
        let handle = app.buttons["ae-home-briefing"]
        guard handle.waitForExistence(timeout: 15) else {
            capture(Self.logPrefix + "NO-BRIEFING-HANDLE")
            XCTFail("The map home shows no briefing handle. Screenshot attached.")
            return false
        }
        // Tab selection can finish before the map's overlay has settled.
        // Resolve a fresh, stationary hit target before sending a single tap.
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            handle.exists && handle.isHittable
        }, object: nil)
        _ = XCTWaiter.wait(for: [ready], timeout: 10)
        // A hosted AX query can finish after the waiter's deadline. Judge
        // the current control as well, rather than treating a slow query as
        // proof that this unobstructed button cannot be tapped.
        guard handle.exists, handle.isHittable, waitUntilStill(handle),
              app.buttons["ae-home-briefing"].isHittable else {
            capture(Self.logPrefix + "BRIEFING-HANDLE-NOT-READY")
            XCTFail("The briefing handle did not settle into a hittable control.")
            return false
        }
        // Capture the verified frame once. Element-relative coordinates cause
        // XCTest to resolve the element again during event synthesis; run
        // 34722107862 spent 31 seconds retrying that lookup and delivered no
        // effective tap even though the handle was stationary and hittable.
        // Opening is idempotent: allow one observed retry, never tap again
        // after the sheet appears, and retain evidence of a missed event.
        for attempt in 1...2 {
            if briefingIsOpen { return true }
            let current = app.buttons["ae-home-briefing"]
            guard current.exists, current.isHittable, waitUntilStill(current) else {
                capture(Self.logPrefix + "BRIEFING-MOVED-BEFORE-TAP")
                XCTFail("The briefing handle moved or became unavailable before tap \(attempt); no tap was sent.")
                return false
            }
            let frame = current.frame
            app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
            if app.buttons["ae-briefing-close"].waitForExistence(timeout: 10) { return true }
            capture(Self.logPrefix + "BRIEFING-TAP-ATTEMPT-\(attempt)")
        }
        guard briefingIsOpen else {
            capture(Self.logPrefix + "BRIEFING-DID-NOT-OPEN")
            XCTFail("Pressing the briefing handle did not raise the briefing.")
            return false
        }
        return true
    }

    /// Put the briefing away and return to the world. A no-op when it is not
    /// up, so it is safe to call defensively.
    @discardableResult
    func closeBriefing() -> Bool {
        let close = app.buttons["ae-briefing-close"]
        guard close.exists else { return true }
        guard close.isHittable, waitUntilStill(close) else {
            capture(Self.logPrefix + "BRIEFING-CLOSE-NOT-READY")
            XCTFail("The briefing close control was not stationary and hittable.")
            return false
        }
        let frame = close.frame
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX, dy: frame.midY)).tap()
        let handle = app.buttons["ae-home-briefing"]
        let returned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !close.exists && handle.exists && handle.isHittable
        }, object: nil)
        guard XCTWaiter.wait(for: [returned], timeout: 12) == .completed else {
            capture(Self.logPrefix + "BRIEFING-DID-NOT-CLOSE")
            XCTFail("Closing the briefing did not reveal usable map controls; no background action was tapped.")
            return false
        }
        return true
    }

    /// Drag a control fully into the safe viewport — clear of the navigation
    /// bar and the floating tab bar — and prove it settled before anyone taps.
    ///
    /// Hittability alone includes controls partly under the tab bar, which is
    /// how a confirmed tap can land on the wrong thing. Shared by the
    /// management journeys, which all end on a long form's action.
    func scrollFullyIntoView(_ element: XCUIElement, _ what: String,
                             swipes: Int = 30) {
        var up = true
        var unknownRun = 0
        for _ in 0..<swipes {
            let frame = element.exists ? element.frame : .zero
            let top = app.frame.minY + 120
            // The app frame, not the tab bar's: this screen is reached inside
            // the briefing sheet, which covers the tab bar — a hidden tab bar
            // still reports a frame, and reserving space for it left the last
            // control permanently short of the bound. `isHittable` below is
            // what proves the control is not occluded.
            let bottom = app.frame.maxY - 40
            if !frame.isEmpty, frame.minY >= top, frame.midY <= bottom, element.isHittable {
                XCTAssertTrue(waitUntilStill(element))
                return
            }
            if frame.isEmpty {
                // An unrealised element could be above or below. Sweep one
                // way, then the other, so "the tier panel after a reset" —
                // which is above the button that was just tapped — is found
                // too.
                if unknownRun >= 5 {
                    up.toggle()
                    unknownRun = 0
                }
                unknownRun += 1
            } else {
                up = frame.minY >= top
            }
            // A full-screen swipe, not a hand-built coordinate drag: the drag
            // started too near the floating tab bar on some layouts and
            // simply did not move the scroll view.
            if up { app.swipeUp() } else { app.swipeDown() }
            Thread.sleep(forTimeInterval: 0.4)
        }
        // Never touch the element in the message: `identifier` on an element
        // below the fold resolves a snapshot that does not exist and throws,
        // turning a clean failure into an XCUITest error.
        XCTFail("\(what) did not become fully visible after scrolling")
    }
}
