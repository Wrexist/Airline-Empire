import XCTest
import AirlineEmpireCore
@testable import AirlineEmpire

/// The Home "next move" row is a pure derivation of the snapshot, so it is
/// tested on hand-built states rather than through the map.
final class HomeNextMoveTests: XCTestCase {
    /// A player at ARN with one leased aircraft flying ARN–CDG, past the
    /// first-session arc (a landed flight ends onboarding for good).
    private func flyingPlayer() throws -> (engine: SimulationEngine, player: AirlineID, route: Route) {
        let catalog = try ContentCatalog.loadBundled()
        let engine = SimulationEngine(state: ScenarioBootstrap.newGame(
            scenario: "founder", worldSeed: 42, startYear: 2030),
            systems: GamePipeline.standard(), catalog: catalog)
        XCTAssertEqual(engine.applyNow(FoundAirlineCommand(airlineName: "Next Move Air",
            kind: .player, homeAirport: "ARN", startingCash: .dollars(150_000_000))), .applied)
        let player = try XCTUnwrap(engine.state.playerAirline?.id)
        XCTAssertEqual(engine.applyNow(LeaseAircraftCommand(lessee: player,
            type: "MR180", termMonths: 60)), .applied)
        XCTAssertEqual(engine.applyNow(OpenRouteCommand(airline: player, origin: "ARN",
            destination: "CDG", dailyRoundTrips: 2, ticketPrice: .dollars(180))), .applied)
        let route = try XCTUnwrap(engine.state.routes(of: player).first)
        let aircraft = try XCTUnwrap(engine.state.fleet(of: player).first)
        XCTAssertEqual(engine.applyNow(AssignAircraftToRouteCommand(airline: player,
            route: route.id, aircraftID: aircraft.id)), .applied)
        return (engine, player, route)
    }

    private func resolve(_ state: GameState, catalog: ContentCatalog?,
                         player: AirlineID) throws -> HomeNextMove? {
        let mapCatalog = try ContentCatalog.loadBundled()
        return HomeNextMove.resolve(snapshot: state,
                                    model: state.mapModel(catalog: mapCatalog),
                                    catalog: catalog,
                                    fleetSummary: state.fleetSummary(for: player))
    }

    /// MAP-01: an aircraft on order is not idle. It used to match the idle
    /// step and read "0 aircraft are idle", linking to an aircraft Core
    /// refuses to assign.
    func testOrderedAircraftIsNotIdle() throws {
        let (engine, player, _) = try flyingPlayer()
        XCTAssertEqual(engine.applyNow(BuyNewAircraftCommand(buyer: player, type: "MR180")), .applied)
        var state = engine.state
        state.progression.counters.flightsCompleted = 1
        let ordered = try XCTUnwrap(state.fleet(of: player).first { $0.status.isOnOrder })
        XCTAssertEqual(state.fleetSummary(for: player).idle, 0)

        let move = try resolve(state, catalog: engine.catalog, player: player)
        XCTAssertNotEqual(move?.move, .aircraft(ordered.id))
        XCTAssertFalse(move?.title.contains("0 aircraft") ?? false,
                       "Row title was \(move?.title ?? "nil")")
    }

    /// The idle step still fires for a delivered aircraft with no route.
    func testDeliveredUnassignedAircraftIsIdle() throws {
        let (engine, player, _) = try flyingPlayer()
        XCTAssertEqual(engine.applyNow(LeaseAircraftCommand(lessee: player,
            type: "MR180", termMonths: 60)), .applied)
        var state = engine.state
        state.progression.counters.flightsCompleted = 1
        let spare = try XCTUnwrap(state.fleet(of: player).first {
            $0.assignedRoute == nil && $0.status.isActive })

        let move = try XCTUnwrap(try resolve(state, catalog: engine.catalog, player: player))
        XCTAssertEqual(move.move, .aircraft(spare.id))
        XCTAssertEqual(move.title, "One aircraft is idle")
    }

    /// MAP-02: "Nothing is flying" is about the player's flights. A rival in
    /// the air used to make the branch unreachable.
    func testRivalFlightDoesNotHideStartClock() throws {
        let (engine, player, _) = try flyingPlayer()
        XCTAssertEqual(engine.applyNow(FoundAirlineCommand(airlineName: "Rival Air",
            kind: .ai, homeAirport: "LHR", startingCash: .dollars(150_000_000))), .applied)
        let rival = try XCTUnwrap(engine.state.airlines.values.first { $0.name == "Rival Air" }).id
        XCTAssertEqual(engine.applyNow(LeaseAircraftCommand(lessee: rival,
            type: "MR180", termMonths: 60)), .applied)
        XCTAssertEqual(engine.applyNow(OpenRouteCommand(airline: rival, origin: "LHR",
            destination: "CDG", dailyRoundTrips: 2, ticketPrice: .dollars(180))), .applied)
        let rivalRoute = try XCTUnwrap(engine.state.routes(of: rival).first)
        let rivalAircraft = try XCTUnwrap(engine.state.fleet(of: rival).first)

        var state = engine.state
        state.progression.counters.flightsCompleted = 1
        // No player flight anywhere; one rival flight airborne.
        state.flights = [:]
        let id = FlightID(raw: 999)
        state.flights[id] = Flight(id: id, route: rivalRoute.id, aircraft: rivalAircraft.id,
            kind: .revenue, from: rivalRoute.origin, to: rivalRoute.destination,
            distanceKm: rivalRoute.distanceKm, flightMinutes: 90,
            scheduledDeparture: state.clock.now)
        state.flights[id]?.phase = .enRoute(actualDeparture: state.clock.now)

        // No catalog: the solvency, onboarding and growth steps need one, and
        // this test is about the last step only.
        let move = try resolve(state, catalog: nil, player: player)
        XCTAssertEqual(move?.move, .startClock)
    }
}

/// MAP-10: the Profit layer's hint counts only routes that are actually weak.
final class MapOverlayHintTests: XCTestCase {
    func testProfitHintIgnoresGroundedRoutesAndAnEmptyNetwork() throws {
        XCTAssertNil(MapOverlayHint.profitabilityText(routes: []))
        let catalog = try ContentCatalog.loadBundled()
        let engine = SimulationEngine(state: ScenarioBootstrap.newGame(
            scenario: "founder", worldSeed: 42, startYear: 2030),
            systems: GamePipeline.standard(), catalog: catalog)
        XCTAssertEqual(engine.applyNow(FoundAirlineCommand(airlineName: "Hint Air",
            kind: .player, homeAirport: "ARN", startingCash: .dollars(150_000_000))), .applied)
        let player = try XCTUnwrap(engine.state.playerAirline?.id)
        XCTAssertEqual(engine.applyNow(OpenRouteCommand(airline: player, origin: "ARN",
            destination: "CDG", dailyRoundTrips: 2, ticketPrice: .dollars(180))), .applied)
        let routes = engine.state.mapModel(catalog: catalog).routes.filter(\.isPlayer)
        XCTAssertEqual(routes.map(\.health), [.grounded])
        // A route with no aircraft is the Network hint's business, not
        // "losing money".
        XCTAssertEqual(MapOverlayHint.profitabilityText(routes: routes),
                       "Every route is carrying its weight.")
    }
}
