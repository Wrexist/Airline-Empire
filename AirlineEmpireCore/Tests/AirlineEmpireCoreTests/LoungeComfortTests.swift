import Testing
@testable import AirlineEmpireCore

/// The airline lounge feeds comfort reputation (docs/HUB_PROGRESSION_PLAN.md
/// §9.7, tasks/DECISIONS.md D-018): each measured aircraft counts the lounge
/// comfort its route meets — the demand term's own figure — seat-weighted,
/// and the lift stops at the tuning's cap.
@Suite("Lounge comfort reputation")
struct LoungeComfortTests {
    private func context(_ state: GameState, _ catalog: ContentCatalog) -> SimContext {
        .init(previous: state.clock.now, current: state.clock.now, tick: .minutes(0),
              catalog: catalog, events: EventCollector(), progressionCeiling: .empire)
    }

    private func withLounges(_ state: GameState, _ airline: AirlineID,
                             _ lounges: [AirportCode: Int]) -> GameState {
        var state = state
        state.airlines[airline]?.airportFacilities = lounges.mapValues { AirportFacilities(lounge: $0) }
        return state
    }

    @Test func aLoungeOnTheRouteRaisesTheComfortTargetByItsStatedAmount() throws {
        let (catalog, engine, airline, _, routeID) = try FlightOpsTests.operating()
        let tuning = catalog.tuning.airportServices
        let route = try #require(engine.state.routes[routeID])
        let cabins = try #require(ReputationSystem.seatWeightedComfort(
            of: ReputationSystem.comfortFleet(of: airline, state: engine.state), catalog: catalog))
        #expect(cabins < 0.9)
        #expect(ReputationSystem.comfortTarget(of: airline, state: engine.state, catalog: catalog) == cabins)

        // One level at one end: the route meets half a level on average,
        // exactly what the demand comfort term counts.
        let one = withLounges(engine.state, airline, [route.origin: 1])
        let expected = tuning.loungeComfortPerLevel / 2
        #expect(abs(try #require(one.airlines[airline]).loungeComfort(on: route, tuning: tuning) - expected) < 1e-12)
        let target = try #require(ReputationSystem.comfortTarget(of: airline, state: one, catalog: catalog))
        #expect(abs(target - (cabins + expected)) < 1e-12)

        // The daily drift moves toward it: one day's step is the drift rate
        // times the lift, and nothing else changes in the comfort component.
        var plain = engine.state, lounged = one
        ReputationSystem().update(state: &plain, context: context(plain, catalog))
        ReputationSystem().update(state: &lounged, context: context(lounged, catalog))
        let step = lounged.airlines[airline]!.reputation.comfort - plain.airlines[airline]!.reputation.comfort
        #expect(abs(step - catalog.tuning.reputation.driftRate * expected) < 1e-12)
    }

    @Test func theLiftIsCappedAndALoungeOffTheNetworkAddsNothing() throws {
        let (catalog, engine, airline, _, routeID) = try FlightOpsTests.operating()
        let tuning = catalog.tuning.airportServices
        let route = try #require(engine.state.routes[routeID])
        let cabins = try #require(ReputationSystem.comfortTarget(of: airline, state: engine.state, catalog: catalog))

        // Flagship lounges at both ends would be 0.08; the cap holds it.
        #expect(2 * tuning.loungeComfortPerLevel > tuning.loungeComfortReputationCap)
        let both = withLounges(engine.state, airline, [route.origin: 2, route.destination: 2])
        let capped = try #require(ReputationSystem.comfortTarget(of: airline, state: both, catalog: catalog))
        #expect(abs(capped - (cabins + tuning.loungeComfortReputationCap)) < 1e-12)

        // A lounge where none of the fleet flies is worth nothing here.
        let elsewhere = try #require(catalog.airports.keys.sorted().first {
            $0 != route.origin && $0 != route.destination })
        let away = withLounges(engine.state, airline, [elsewhere: 2])
        #expect(ReputationSystem.comfortTarget(of: airline, state: away, catalog: catalog) == cabins)

        // The screen reads the engine's own numbers.
        let snapshot = try #require(FleetComfortSnapshot.make(airline: airline, state: both, catalog: catalog))
        #expect(snapshot.target == capped)
        #expect(abs(snapshot.loungeComfort - tuning.loungeComfortReputationCap) < 1e-12)
        #expect(abs(snapshot.loungeGain - tuning.loungeComfortReputationCap) < 1e-12)

        // Over weeks the component settles at the capped target.
        let settled = SimulationEngine(state: both, systems: [ReputationSystem()], catalog: catalog)
        settled.advance(ticks: Fixtures.ticksPerDay * 150)
        #expect(abs(settled.state.airlines[airline]!.reputation.comfort - capped) < 0.01)
    }

    @Test func theCapIsContentAndValidated() throws {
        let catalog = try ContentCatalog.loadBundled()
        #expect(catalog.tuning.airportServices.loungeComfortReputationCap
                == AirportFacilityTuning.standard.loungeComfortReputationCap)
        #expect(AirportFacilityTuning.standard.loungeComfortReputationCap == 0.05)
        #expect(!AirportFacilityTuning(loungeComfortReputationCap: 0.5).isValid)
        #expect(AirportFacilityTuning(loungeComfortReputationCap: 0).isValid)
        // The station card says it, from the same number.
        let (_, scope) = AirportServiceReadModel.describe(.lounge, level: 1, tuning: .standard)
        #expect(scope.contains("comfort reputation, by up to 5 points"))
    }
}
