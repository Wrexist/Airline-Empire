import Testing
import Foundation
@testable import AirlineEmpireCore

/// TD-035 and TD-036 (docs/RIVAL_ESTIMATOR_2026-12.md): the estimator
/// prices the flights that will fly, and the rival ranks a market at the
/// frequency its airframe would settle at rather than at its maximum.
@Suite("Schedule realisation")
struct ScheduleRealisationTests {
    static func minutes(_ catalog: ContentCatalog, _ origin: AirportCode, _ destination: AirportCode,
                        _ spec: AircraftTypeSpec) throws -> Int64 {
        FlightSchedulingSystem.flightMinutes(
            distanceKm: try #require(catalog.distanceKm(origin, destination)),
            cruiseSpeedKmh: spec.cruiseSpeedKmh,
            overheadMinutes: catalog.tuning.ops.flightOverheadMinutes)
    }

    /// With no disruption at all, a loose day flies every leg, and a packed
    /// one still loses legs: tick rounding makes each back-to-back leg a
    /// little later than planned until one is past the expiry and goes,
    /// with its return. Frankfurt–London on a KT95 is five rotations in
    /// 1,030 of the day's 1,080 minutes; the ledger flies 76% of it.
    @Test func aPackedDayLosesLegsToTickDriftAlone() throws {
        let catalog = try ContentCatalog.loadBundled()
        let ops = catalog.tuning.ops
        let spec = try #require(catalog.aircraftType("KT95"))
        let loose = ScheduleRealisation.flyingDay(
            flightMinutes: try Self.minutes(catalog, "HAM", "LHR", spec),
            turnaroundMinutes: Int64(spec.turnaroundMinutes), rotations: 4,
            disruption: 0, ops: ops, tickMinutes: ScenarioBootstrap.standardTickMinutes)
        #expect(loose.flights == 8)
        let packed = ScheduleRealisation.flyingDay(
            flightMinutes: try Self.minutes(catalog, "FRA", "LHR", spec),
            turnaroundMinutes: Int64(spec.turnaroundMinutes), rotations: 5,
            disruption: 0, ops: ops, tickMinutes: ScenarioBootstrap.standardTickMinutes)
        #expect(packed.flights == 8, "the ninth and tenth legs expire on drift alone")
        #expect(packed.busyAtMidnight == 0)
    }

    /// Pure: the same question twice gives the same bits (the memo is
    /// transparent), and the rate is a rate.
    @Test func theModelIsDeterministicAndBounded() throws {
        let catalog = try ContentCatalog.loadBundled()
        for code in catalog.orderedAircraftTypeCodes {
            let spec = try #require(catalog.aircraftType(code))
            for distance in [400, 900, 1_600, 3_000] {
                let maximum = FlightSchedulingSystem.roundTripsPerAircraftPerDay(
                    distanceKm: distance, spec: spec, ops: catalog.tuning.ops)
                guard maximum > 0 else { continue }
                for rotations in 1...maximum {
                    let first = ScheduleRealisation.completionRate(
                        distanceKm: distance, spec: spec, rotationsPerDay: rotations,
                        ops: catalog.tuning.ops, fleet: catalog.tuning.fleet)
                    let again = ScheduleRealisation.completionRate(
                        distanceKm: distance, spec: spec, rotationsPerDay: rotations,
                        ops: catalog.tuning.ops, fleet: catalog.tuning.fleet)
                    #expect(first.bitPattern == again.bitPattern)
                    #expect(first > 0.5 && first < 1, "\(code) \(distance) km × \(rotations)")
                }
            }
        }
    }

    /// Rotations past one airframe's day are flown by the airframes the
    /// scheduler would need, not crammed into one impossible day.
    @Test func aFrequencyBeyondOneAirframeIsSpreadAcrossAirframes() throws {
        let catalog = try ContentCatalog.loadBundled()
        let spec = try #require(catalog.aircraftType("KT95"))
        let distance = try #require(catalog.distanceKm("HAM", "LHR"))
        func operation(_ rotations: Int) -> ScheduleRealisation.Operation {
            ScheduleRealisation.expectedOperation(
                distanceKm: distance, spec: spec, rotationsPerDay: rotations,
                ops: catalog.tuning.ops, fleet: catalog.tuning.fleet)
        }
        // Four rotations is one airframe's day; eight is two of them.
        #expect(abs(operation(8).flightsPerDay - 2 * operation(4).flightsPerDay) < 1e-9)
    }

    /// The model against the engine: one airframe flown for six months at
    /// its maximum rotations, every flight it books against the model's
    /// expectation. Measured over 77 routes and airframes (`ae-demand
    /// completion`), the mean error is half a point; two points is the
    /// bound for a single route, a loose day and a packed one.
    @Test(arguments: [("HAM", "LHR", "KT95"), ("FRA", "LHR", "KT95")])
    func theModelMatchesWhatTheEngineFlies(_ pair: (String, String, String)) throws {
        let catalog = try ContentCatalog.loadBundled()
        let origin = AirportCode(pair.0), destination = AirportCode(pair.1)
        let spec = try #require(catalog.aircraftType(AircraftTypeCode(pair.2)))
        var systems = GamePipeline.standard()
        systems.removeAll { $0.id == CompetitorAISystem().id }
        let engine = SimulationEngine(state: Fixtures.newState(seed: 2030),
                                      systems: systems, catalog: catalog)
        _ = engine.applyNow(FoundAirlineCommand(
            airlineName: "Completion Air", kind: .player, homeAirport: origin,
            startingCash: Money.dollars(400_000_000)))
        let airline = try #require(engine.state.playerAirline).id
        #expect(engine.applyNow(LeaseAircraftCommand(lessee: airline, type: spec.code,
                                                     termMonths: 60)) == .applied)
        let aircraft = try #require(engine.state.fleet(of: airline).first)
        let distance = try #require(catalog.distanceKm(origin, destination))
        let rotations = FlightSchedulingSystem.roundTripsPerAircraftPerDay(
            distanceKm: distance, spec: spec, ops: catalog.tuning.ops)
        let fare = DemandSystem.referenceFare(distanceKm: distance, tuning: catalog.tuning.demand)
        #expect(engine.applyNow(OpenRouteCommand(
            airline: airline, origin: origin, destination: destination,
            dailyRoundTrips: rotations, ticketPrice: Money(rounding: fare))) == .applied)
        let route = try #require(engine.state.routes(of: airline).first)
        #expect(engine.applyNow(AssignAircraftToRouteCommand(
            airline: airline, route: route.id, aircraftID: aircraft.id)) == .applied)

        let days = 180
        engine.advance(ticks: Fixtures.ticksPerDay * 30)
        let before = try #require(engine.state.routes[route.id]).stats.flightsCompleted
        engine.advance(ticks: Fixtures.ticksPerDay * days)
        let flown = try #require(engine.state.routes[route.id]).stats.flightsCompleted - before
        let ledger = Double(flown) / Double(days * rotations * 2)
        let model = ScheduleRealisation.completionRate(
            distanceKm: distance, spec: spec, rotationsPerDay: rotations,
            ops: catalog.tuning.ops, fleet: catalog.tuning.fleet)
        #expect(abs(ledger - model) < 0.02, "ledger \(ledger) model \(model)")
    }

    /// TD-035 in `airframeDayValue`: on a market far bigger than the
    /// airframe, revenue is the seats of the flights that fly on a flying
    /// day, over the days the airframe is not in a check — less than every
    /// scheduled seat full.
    @Test func theDayValueSellsOnlyTheFlightsThatFly() throws {
        let catalog = try ContentCatalog.loadBundled()
        let state = Fixtures.newState()
        let spec = try #require(catalog.aircraftType("KT95"))
        let origin = try #require(catalog.airport("FRA"))
        let destination = try #require(catalog.airport("LHR"))
        let distance = try #require(catalog.distanceKm("FRA", "LHR"))
        let rotations = 5
        let revenue = CompetitorAISystem.airframeDayValue(
            distanceKm: distance, passengersPerDay: 1_000_000, spec: spec, fareRatio: 1,
            serviceTier: .standard, origin: origin, destination: destination,
            state: state, catalog: catalog, rotationsPerDay: rotations, basis: .revenue)
        let operation = ScheduleRealisation.expectedOperation(
            distanceKm: distance, spec: spec, rotationsPerDay: rotations,
            ops: catalog.tuning.ops, fleet: catalog.tuning.fleet)
        let fare = DemandSystem.referenceFare(distanceKm: distance, tuning: catalog.tuning.demand)
        #expect(abs(revenue - operation.flightsPerFlyingDay * Double(spec.seats) * fare
                    * operation.availability) < 0.01)
        #expect(revenue < 0.8 * Double(rotations * 2 * spec.seats) * fare,
                "a packed day was priced as if every leg flew")
    }

    /// TD-036 in the rival's ranking: a candidate is scored at the
    /// frequency its airframe would settle at, which opens at
    /// `initialRoundTrips` and never exceeds what the airframe can rotate.
    @Test func candidatesAreScoredAtTheirSettledFrequency() throws {
        let catalog = try ContentCatalog.loadBundled()
        let engine = SimulationEngine(state: Fixtures.newState(seed: 44),
                                      systems: GamePipeline.standard(), catalog: catalog)
        let profile = AIProfile(archetype: .lowCost)
        _ = engine.applyNow(FoundAirlineCommand(
            airlineName: "Settled Air", kind: .ai, homeAirport: "IST",
            startingCash: Money.dollars(120_000_000), aiProfile: profile))
        let airline = try #require(engine.state.airlines.values.first)
        let spec = try #require(catalog.aircraftType("NA160"))
        let state = engine.state
        let tuning = catalog.tuning.ai
        let origin = try #require(catalog.airport("IST"))
        let scored = CompetitorAISystem.candidateMarkets(
            from: "IST", airline: airline, spec: spec, profile: profile,
            state: state, catalog: catalog, tuning: tuning).filter { $0.score != nil }
        #expect(!scored.isEmpty)
        let opsTuning = catalog.tuning.ops
        let reputation = airline.reputation.demandMultiplier(tuning: catalog.tuning.reputation)
        /// The load the rule reads at `rotations`: demand over the seats of
        /// the flights that will fly.
        func load(_ destination: AirportSpec, _ distance: Int, _ rotations: Int) -> Double {
            let demand = DemandSystem.serviceDemand(
                origin: origin.code, destination: destination.code, spec: spec,
                roundTripsPerDay: rotations, fareRatio: profile.priceFactor,
                reputationMultiplier: reputation, incumbents: [], state: state, catalog: catalog)
            return demand.capturedPerDay / (ScheduleRealisation.expectedOperation(
                distanceKm: distance, spec: spec, rotationsPerDay: rotations,
                ops: opsTuning, fleet: catalog.tuning.fleet).flightsPerFlyingDay * Double(spec.seats))
        }
        for candidate in scored {
            let destination = try #require(catalog.airport(candidate.destination))
            let settled = CompetitorAISystem.settledRotations(
                origin: origin, destination: destination, distanceKm: candidate.distanceKm,
                spec: spec, fareRatio: profile.priceFactor, reputationMultiplier: reputation,
                incumbents: [], state: state, catalog: catalog, tuning: tuning)
            let opening = min(tuning.initialRoundTrips, FlightSchedulingSystem
                .roundTripsPerAircraftPerDay(distanceKm: candidate.distanceKm, spec: spec,
                                             ops: opsTuning))
            let maximum = FlightSchedulingSystem.roundTripsPerAircraftPerDay(
                distanceKm: candidate.distanceKm, spec: spec, ops: opsTuning)
            #expect(settled >= opening && settled <= maximum)
            // The load rule, exactly: it stopped because the load fell to
            // the line, or because the airframe's day was full; and every
            // trip it added was asked for by a load above the line.
            if settled < maximum {
                #expect(load(destination, candidate.distanceKm, settled) <= tuning.expandLoadFactor)
            }
            if settled > opening {
                #expect(load(destination, candidate.distanceKm, settled - 1) > tuning.expandLoadFactor)
            }
            let estimate = CompetitorAISystem.airframeDayEstimate(
                origin: origin, destination: destination, distanceKm: candidate.distanceKm,
                spec: spec, fareRatio: profile.priceFactor, serviceTier: airline.serviceTier,
                reputationMultiplier: reputation, rotationsPerDay: settled,
                state: state, catalog: catalog)
            #expect(candidate.score == estimate.value, "\(candidate.destination)")
        }

        // A market too thin to fill the opening schedule settles there: at
        // three times the reference fare Hamburg–London fills nothing like a
        // NA160's four rotations, and the old estimate priced all four.
        let hamburg = try #require(catalog.airport("HAM"))
        let london = try #require(catalog.airport("LHR"))
        let distance = try #require(catalog.distanceKm("HAM", "LHR"))
        #expect(FlightSchedulingSystem.roundTripsPerAircraftPerDay(
            distanceKm: distance, spec: spec, ops: opsTuning) > tuning.initialRoundTrips)
        #expect(CompetitorAISystem.settledRotations(
            origin: hamburg, destination: london, distanceKm: distance, spec: spec,
            fareRatio: 3.0, reputationMultiplier: 1.0, incumbents: [], state: state,
            catalog: catalog, tuning: tuning) == tuning.initialRoundTrips)
    }
}
