import Testing
@testable import AirlineEmpireCore

/// Regressions for docs/HUB_PROGRESSION_PLAN.md §10, fixed with D-017 and
/// pinned here (tasks/DECISIONS.md D-018): the Efficient Turnarounds
/// programme used to add only slack, and a check that started during the day
/// left that day's flights to expire as cancellations.
@Suite("Plan §10 regressions")
struct PlanFindingsRegressionTests {
    private func context(_ state: GameState, _ catalog: ContentCatalog) -> SimContext {
        .init(previous: state.clock.now, current: state.clock.now, tick: .minutes(0),
              catalog: catalog, events: EventCollector(), progressionCeiling: .empire)
    }

    @Test func efficientTurnaroundsAddARotationWhereTheShorterTurnFitsOne() throws {
        let (catalog, engine, airline, aircraftID) = try RouteFixtures.withAircraft()
        let ops = catalog.tuning.ops
        let spec = try #require(catalog.aircraftType(engine.state.aircraft[aircraftID]!.typeCode))
        var programme = engine.state
        programme.progression.completedPrograms.append(CapabilityCode.efficientTurnarounds.rawValue)
        let faster = programme.turnaroundMinutes(spec: spec, airline: airline)
        #expect(faster < Int64(spec.turnaroundMinutes))

        // A destination from home where the shorter turn fits one more round
        // trip in the operating day, and the route opens there.
        func trips(_ distance: Int, _ turn: Int64?) -> Int {
            FlightSchedulingSystem.roundTripsPerAircraftPerDay(
                distanceKm: distance, spec: spec, ops: ops, turnaroundMinutes: turn)
        }
        var opened: RouteID?
        var plainTrips = 0, fasterTrips = 0
        for destination in catalog.airports.keys.sorted() where destination != "ARN" {
            guard let distance = catalog.distanceKm("ARN", destination), distance <= 2_500,
                  trips(distance, nil) > 0, trips(distance, faster) == trips(distance, nil) + 1 else { continue }
            let open = OpenRouteCommand(airline: airline, origin: "ARN", destination: destination,
                                        dailyRoundTrips: trips(distance, faster), ticketPrice: .dollars(129))
            guard engine.applyNow(open) == .applied else { continue }
            let route = try #require(engine.state.routes.values.first { $0.destination == destination }).id
            guard engine.applyNow(AssignAircraftToRouteCommand(airline: airline, route: route,
                                                               aircraftID: aircraftID)) == .applied else { continue }
            opened = route
            (plainTrips, fasterTrips) = (trips(distance, nil), trips(distance, faster))
            break
        }
        let routeID = try #require(opened, "no route in the catalogue where the programme adds a rotation")

        func legs(_ state: GameState) -> Int {
            var state = state
            state.flights = [:]
            FlightSchedulingSystem().update(state: &state, context: context(state, catalog))
            return state.flights.values.filter { $0.aircraft == aircraftID }.count
        }
        var with = engine.state
        with.progression.completedPrograms.append(CapabilityCode.efficientTurnarounds.rawValue)
        #expect(legs(engine.state) == 2 * plainTrips)
        #expect(legs(with) == 2 * fasterTrips)
        // The demand engine prices the extra rotation too.
        let route = try #require(with.routes[routeID])
        #expect(FlightSchedulingSystem.flyableRoundTrips(route: route, state: with, catalog: catalog)
                == FlightSchedulingSystem.flyableRoundTrips(route: route, state: engine.state, catalog: catalog) + 1)
    }

    @Test func onTheDayWearSendsAnAircraftToACheckItHasNoFlightsAndNothingIsCancelled() throws {
        let (catalog, engine, _, aircraftID, _) = try FlightOpsTests.operating()
        let fleet = catalog.tuning.fleet
        // A few days of flying left before the check, so the check day
        // follows real flying days rather than the test's first tick.
        var state = engine.state
        state.aircraft[aircraftID]?.condition = fleet.maintenanceConditionThreshold
            + fleet.dailyConditionDecay * 2.5
        let running = SimulationEngine(state: state,
                                       systems: GamePipeline.standard().filter { $0.id != "worldEvents" },
                                       catalog: catalog)
        var legsByDay: [Int64: Set<FlightID>] = [:]
        var cancelled: Set<FlightID> = []
        var checkDay: Int64?
        for _ in 0..<(Fixtures.ticksPerDay * 10) {
            running.advance(ticks: 1)
            for flight in running.state.flights.values where flight.aircraft == aircraftID {
                legsByDay[flight.scheduledDeparture.dayIndex, default: []].insert(flight.id)
            }
            for event in running.state.eventLog.recent {
                if case .flightCancelled(let id, _) = event.kind { cancelled.insert(id) }
            }
            if checkDay == nil, case .inMaintenance = running.state.aircraft[aircraftID]!.status {
                checkDay = running.state.clock.now.dayIndex
            }
        }
        let day = try #require(checkDay, "wear never sent the aircraft to a check")
        // It flew before the check, and nothing was put on the board for the
        // day the check started, so nothing could expire.
        #expect(legsByDay.keys.contains { $0 < day })
        #expect(legsByDay[day, default: []].isEmpty)
        let flown = legsByDay.values.reduce(into: Set<FlightID>()) { $0.formUnion($1) }
        #expect(flown.isDisjoint(with: cancelled))
    }
}
