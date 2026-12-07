import XCTest
import UIKit
import AirlineEmpireCore

/// Captures the 3D Hub View in each of the reference clip's shots
/// (docs/HUB_VIEW_3D.md §1) from an earned campaign, so the render can be
/// compared frame for frame with the reference. Both in landscape: the
/// reference's aspect on iPad, and the hub holds an iPhone on its side.
final class HubViewUITests: AEUITestCase {
    override var wantsSunriseWeek: Bool { false }

    /// The Insights panel's "Airline" segment. On iPhone the shell's own
    /// "Airline" tab is still in the hierarchy under the full-screen hub —
    /// the shell keeps its tab bar on any iPhone so a fold cannot rebuild it
    /// (docs/IPHONE_DUO.md) — so the label alone matches two buttons (Hub
    /// view review 39145695323). The panel's is the hittable one outside the
    /// tab bar.
    private var insightsAirlineSegment: XCUIElement {
        let matches = app.buttons.matching(identifier: "Airline")
        let bar = app.tabBars.firstMatch
        let barFrame = bar.exists ? bar.frame : .null
        for index in 0..<matches.count {
            let candidate = matches.element(boundBy: index)
            if candidate.isHittable, !barFrame.contains(candidate.frame) { return candidate }
        }
        return matches.firstMatch
    }

    private func open(extra: [String] = []) throws {
        let bundle = Bundle(for: HubViewUITests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "store-campaign", withExtension: "json"))
        // Held at boarding: the reference's gate shot is the boarding moment
        // (queue, tug at the nose, passengers on the walkway).
        app.launchArguments.append(contentsOf: ["-AEUITestLoadSave", url.path, "-AEUITestProbes",
                                                "-AEUITestOpenHub", "-AEUITestHubStage", "boarding"] + extra)
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        app.activate()
        require(app.descendants(matching: .any)["ae-hub-scene"], "hub scene", timeout: 90)
        require(app.descendants(matching: .any)["ae-hub-timeline"], "turnaround timeline", timeout: 20)
        // Let geometry upload and the camera settle.
        Thread.sleep(forTimeInterval: 6)
    }

    /// The whole screen, in the orientation the player sees. `app.screenshot()`
    /// returns a landscape iPad cropped into a portrait buffer.
    private func frame(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = Self.logPrefix + name
        shot.lifetime = .keepAlways
        add(shot)
    }

    /// Wait for a hub element by identifier, as an assertion. Replaces the
    /// fixed sleeps that preceded `exists` checks (audit CI-07): on a slow
    /// runner the sleep lost the race and the check failed for timing alone.
    /// The short settles left in this file are for the camera, which has no
    /// accessibility signal, and only ever precede a frame, never a check.
    @discardableResult
    private func waitForHub(_ identifier: String, _ what: String,
                            timeout: TimeInterval = 15,
                            file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let found = app.descendants(matching: .any)[identifier].waitForExistence(timeout: timeout)
        XCTAssertTrue(found, "\(what) (\(identifier)) never appeared.", file: file, line: line)
        return found
    }

    private func shot(_ name: String, _ id: String) {
        let button = app.buttons["ae-hub-shot-\(id)"]
        require(button, "shot button \(id)")
        button.tap()
        Thread.sleep(forTimeInterval: 4)
        frame(name)
    }

    func testHubShotsMatchTheReference() throws {
        try open()
        frame("HUB-01-overview")
        XCTAssertTrue(app.descendants(matching: .any)["ae-hub-kpis"].exists)
        shot("HUB-02-gate", "gate")
        shot("HUB-03-terminal", "terminal")
        shot("HUB-04-district", "district")
        let night = app.buttons["ae-hub-night"]
        require(night, "night toggle")
        night.tap()
        Thread.sleep(forTimeInterval: 3)
        frame("HUB-05-district-night")
        shot("HUB-06-overview-night", "overview")
        // The insights panel over the night overview: movements, alerts.
        let insights = app.buttons["ae-hub-insights"]
        require(insights, "insights button")
        insights.tap()
        waitForHub("ae-hub-insights-panel", "the insights panel")
        Thread.sleep(forTimeInterval: 1)
        frame("HUB-07-insights")
        // The routes page: each route's load factor, trips and profit.
        let routes = app.buttons["Routes"]
        if routes.exists {
            routes.tap()
            Thread.sleep(forTimeInterval: 1.5)
            frame("HUB-08-insights-routes")
        }
        // Upgrading from the hub, in daylight: the lounge site's tag on the
        // terminal roof opens the upgrade card and flies to the site. One
        // tap on the world, as a player would; the Insights › Airline row
        // is the fallback.
        insights.tap()
        _ = app.descendants(matching: .any)["ae-hub-insights-panel"].waitForNonExistence(timeout: 5)
        let daylight = app.buttons["ae-hub-daylight"]
        if daylight.exists {
            daylight.tap()
            Thread.sleep(forTimeInterval: 2)
        }
        let site = app.descendants(matching: .any)["ae-hub-site-lounge"]
        if site.waitForExistence(timeout: 5) {
            site.tap()
        } else {
            insights.tap()
            waitForHub("ae-hub-insights-panel", "the insights panel")
            insightsAirlineSegment.tap()
            let lounge = app.buttons["ae-hub-facility-lounge"]
            require(lounge, "lounge row")
            lounge.tap()
        }
        waitForHub("ae-hub-upgrade-card", "the upgrade card")
        Thread.sleep(forTimeInterval: 2)
        frame("HUB-09-upgrade")
        // Order it (two taps: arm, confirm): the works go up on the site and
        // the card follows them until it opens, days later.
        var build = app.buttons["ae-hub-upgrade-build"]
        if !build.exists {
            build = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Build'")).firstMatch
        }
        if build.exists && build.isEnabled {
            build.tap()
            Thread.sleep(forTimeInterval: 0.6)
            build.tap()
            Thread.sleep(forTimeInterval: 2.2)
            frame("HUB-10-ordered")
            Thread.sleep(forTimeInterval: 5)
            frame("HUB-11-works")
        }
        XCUIDevice.shared.orientation = .portrait
    }

    /// Buildings take game days (docs/HUB_PROGRESSION_PLAN.md): a Regional
    /// era hub mid-build shows every stage of the works at once, the lounge's
    /// opening plays as a ceremony, and the hangar's card follows its build.
    func testHubBuildingsGoUpOverTime() throws {
        let bundle = Bundle(for: HubViewUITests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "store-campaign", withExtension: "json"))
        let codec = JSONSaveCodec()
        var state = try codec.decode(Data(contentsOf: url))
        var player = try XCTUnwrap(state.playerAirline)
        let home = player.homeAirport
        let day = state.clock.now.dayIndex * GameCalendar.minutesPerDay
        func works(_ service: AirportService, to level: Int, progress: Double, days: Int64) -> FacilityConstruction {
            let started = day - Int64(Double(days) * progress) * GameCalendar.minutesPerDay
            return FacilityConstruction(airport: home, service: service, level: level, fromLevel: level - 1,
                                        startedAt: SimTime(rawMinutes: started),
                                        completesAt: SimTime(rawMinutes: started + days * GameCalendar.minutesPerDay),
                                        cost: .zero)
        }
        state.progression.era = .regional
        player.airportFacilities = [home: AirportFacilities(lounge: 1, groundServices: 0)]
        player.facilityConstructions = [
            works(.lounge, to: 2, progress: 0.6, days: 14),      // crane over the roof
            works(.ground, to: 1, progress: 0.1, days: 7),       // hoarding
            works(.hangar, to: 1, progress: 0.35, days: 30),     // groundworks
            works(.crewBase, to: 1, progress: 0.85, days: 21),   // cladding
        ]
        state.airlines[player.id] = player
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("hub-buildings.aesave")
        try codec.encode(state).write(to: fixture)
        defer { try? FileManager.default.removeItem(at: fixture) }

        app.launchArguments.append(contentsOf: ["-AEUITestLoadSave", fixture.path, "-AEUITestProbes",
                                                "-AEUITestOpenHub", "-AEUITestHubCeremony", "lounge"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        app.activate()
        require(app.descendants(matching: .any)["ae-hub-scene"], "hub scene", timeout: 90)
        // The lounge's opening: the camera flies to it, it rises, the toast.
        require(app.descendants(matching: .any)["ae-hub-toast"], "opening toast", timeout: 40)
        Thread.sleep(forTimeInterval: 1.4)
        frame("HUB-12-ceremony")
        waitForHub("ae-hub-upgrade-progress", "the opened lounge's progress")
        Thread.sleep(forTimeInterval: 3)
        frame("HUB-13-opened")
        // Every stage of the works from the overview.
        let close = app.buttons["Close upgrade"]
        if close.exists {
            close.tap()
            _ = close.waitForNonExistence(timeout: 5)
        }
        shot("HUB-14-works", "overview")
        // The status and the hub's story in Insights › Airline, then the
        // hangar's card from its row: its stage, progress and opening day.
        let insights = app.buttons["ae-hub-insights"]
        require(insights, "insights button")
        insights.tap()
        waitForHub("ae-hub-insights-panel", "the insights panel")
        let airline = insightsAirlineSegment
        require(airline, "Airline tab")
        airline.tap()
        waitForHub("ae-hub-status", "the hub status")
        Thread.sleep(forTimeInterval: 0.5)
        frame("HUB-15-status")
        let hangar = app.buttons["ae-hub-facility-hangar"]
        for _ in 0..<3 where !hangar.isHittable { app.descendants(matching: .any).matching(identifier: "ae-hub-insights-panel").firstMatch.swipeUp() }
        if hangar.waitForExistence(timeout: 5) {
            hangar.tap()
            waitForHub("ae-hub-upgrade-progress", "the hangar's progress")
            Thread.sleep(forTimeInterval: 2)
            frame("HUB-16-hangar-works")
        }
        XCUIDevice.shared.orientation = .portrait
    }

    /// Hub Phase D (docs/HUB_PROGRESSION_PLAN.md §4): a National-era hub
    /// with its dedicated pier open — the pier in the airline's colours with
    /// its branded bridges, its opening, the card with the flagship level's
    /// blueprint, and the overview and gate shot along it.
    func testDedicatedPierInYourColours() throws {
        let bundle = Bundle(for: HubViewUITests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "store-campaign", withExtension: "json"))
        let codec = JSONSaveCodec()
        var state = try codec.decode(Data(contentsOf: url))
        var player = try XCTUnwrap(state.playerAirline)
        let home = player.homeAirport
        state.progression.era = .national
        player.airportFacilities = [home: AirportFacilities(lounge: 1, groundServices: 1, hangar: 1,
                                                            crewBase: 1, pier: 1)]
        player.facilityConstructions = nil
        state.airlines[player.id] = player
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("hub-pier.aesave")
        try codec.encode(state).write(to: fixture)
        defer { try? FileManager.default.removeItem(at: fixture) }

        app.launchArguments.append(contentsOf: ["-AEUITestLoadSave", fixture.path, "-AEUITestProbes",
                                                "-AEUITestOpenHub", "-AEUITestHubStage", "boarding",
                                                "-AEUITestHubCeremony", "pier"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        app.activate()
        require(app.descendants(matching: .any)["ae-hub-scene"], "hub scene", timeout: 90)
        // The opening: the camera flies to the pier, it goes up in the
        // airline's colours, the toast.
        require(app.descendants(matching: .any)["ae-hub-toast"], "opening toast", timeout: 40)
        Thread.sleep(forTimeInterval: 1.4)
        frame("HUB-17-pier-ceremony")
        Thread.sleep(forTimeInterval: 5)
        frame("HUB-18-pier-open")
        XCTAssertTrue(app.descendants(matching: .any)["ae-hub-upgrade-card"].exists)
        let close = app.buttons["Close upgrade"]
        if close.exists { close.tap() }
        Thread.sleep(forTimeInterval: 1)
        shot("HUB-19-pier-overview", "overview")
        // Gate 1 is on the westmost pier: the branded bridge at the jet.
        shot("HUB-20-pier-gate", "gate")
        XCUIDevice.shared.orientation = .portrait
    }

    /// Hub Phase E (docs/HUB_PROGRESSION_PLAN.md): the transfer centre on
    /// the terminal roof's west end and its opening, the Hub banners on the
    /// landside face, connecting travellers walking the hall's mezzanine in
    /// the cutaway, and the transfer flows in Insights.
    func testTransferCentreMakesAHub() throws {
        let bundle = Bundle(for: HubViewUITests.self)
        let url = try XCTUnwrap(bundle.url(forResource: "store-campaign", withExtension: "json"))
        let codec = JSONSaveCodec()
        var state = try codec.decode(Data(contentsOf: url))
        var player = try XCTUnwrap(state.playerAirline)
        let home = player.homeAirport
        state.progression.era = max(state.progression.era, .national)
        var built = player.facilities(at: home)
        built.hangar = max(1, built.hangar)
        built.crewBase = 1
        built.transferCentre = 1
        var stations = player.airportFacilities ?? [:]
        stations[home] = built
        player.airportFacilities = stations
        player.facilityConstructions = nil
        var statuses = player.hubStatuses ?? [:]
        statuses[home] = .hub
        player.hubStatuses = statuses
        // Today's connections between the player's own routes at home, as
        // the simulation books them each morning.
        let spokes = Array(state.routes(of: player.id).filter { $0.servesAirport(home) && $0.isOperating }.prefix(4))
        var flows: [ConnectingFlow] = []
        for (i, first) in spokes.enumerated() {
            for second in spokes.dropFirst(i + 1) {
                let from = first.origin == home ? first.destination : first.origin
                let to = second.origin == home ? second.destination : second.origin
                flows.append(ConnectingFlow(origin: from, hub: home, destination: to, inbound: first.id,
                                            outbound: second.id, passengers: 40 + 9 * flows.count,
                                            fare: first.ticketPrice + second.ticketPrice,
                                            connections: 2, averageWaitMinutes: 55))
            }
        }
        player.connectingFlowsToday = flows.isEmpty ? nil : flows
        player.hubTransfers = [home: HubTransferTally(thisMonth: 4_200, lastMonth: 3_900)]
        state.airlines[player.id] = player
        let fixture = FileManager.default.temporaryDirectory.appendingPathComponent("hub-transfer.aesave")
        try codec.encode(state).write(to: fixture)
        defer { try? FileManager.default.removeItem(at: fixture) }

        app.launchArguments.append(contentsOf: ["-AEUITestLoadSave", fixture.path, "-AEUITestProbes",
                                                "-AEUITestOpenHub", "-AEUITestHubCeremony", "transferCentre"])
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        app.activate()
        require(app.descendants(matching: .any)["ae-hub-scene"], "hub scene", timeout: 90)
        // The opening, replayed: the camera at the roof's west end.
        require(app.descendants(matching: .any)["ae-hub-toast"], "opening toast", timeout: 40)
        Thread.sleep(forTimeInterval: 1.4)
        frame("HUB-17-transfer-centre")
        Thread.sleep(forTimeInterval: 5)
        frame("HUB-18-transfer-opened")
        let close = app.buttons["Close upgrade"]
        if close.exists { close.tap() }
        Thread.sleep(forTimeInterval: 1)
        // The hub from the overview (banners on the landside face, the fan
        // leaving in banks), then the hall with travellers changing piers.
        shot("HUB-19-hub-overview", "overview")
        shot("HUB-20-transfer-hall", "terminal")
        shot("HUB-21-overview", "overview")
        let insights = app.buttons["ae-hub-insights"]
        require(insights, "insights button")
        insights.tap()
        Thread.sleep(forTimeInterval: 2)
        let panel = app.descendants(matching: .any).matching(identifier: "ae-hub-insights-panel").firstMatch
        if panel.exists { panel.swipeUp() }
        Thread.sleep(forTimeInterval: 1)
        frame("HUB-22-transfers")
        XCUIDevice.shared.orientation = .portrait
    }

    func testCloseReturnsToTheMap() throws {
        try open()
        let close = app.buttons["ae-hub-close"]
        require(close, "close button")
        close.tap()
        let scene = app.descendants(matching: .any)["ae-hub-scene"]
        // A synthesized tap can be lost while the 3D view renders flat out
        // on a slow simulator (seen on iPhone: the button and the whole hub
        // still there, untouched). The button is unconditional, so a second
        // tap is the same act; the hub must still go.
        if !scene.waitForNonExistence(timeout: 8), close.exists {
            close.tap()
        }
        XCTAssertTrue(scene.waitForNonExistence(timeout: 10))
        XCUIDevice.shared.orientation = .portrait
    }
}
