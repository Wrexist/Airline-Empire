import Testing
@testable import AirlineEmpireCore

enum AIFixtures {
    /// Player + N competitors in the real world, all through commands.
    static func world(competitors: Int, seed: UInt64 = 42) throws
        -> (SimulationEngine, AirlineID) {
        let catalog = try ContentCatalog.loadBundled()
        let engine = SimulationEngine(state: Fixtures.newState(seed: seed),
                                      systems: GamePipeline.standard(), catalog: catalog)
        _ = engine.applyNow(FoundAirlineCommand(
            airlineName: "Player Air", kind: .player, homeAirport: "ARN",
            startingCash: Money.dollars(150_000_000)))
        let player = engine.state.airlines.values.first!.id
        WorldSetup.createCompetitors(engine: engine, count: competitors,
                                     playerHome: "ARN")
        return (engine, player)
    }
}

@Suite("Competitor AI")
struct CompetitorAITests {
    enum CashSituation: CaseIterable { case generating, principalDrain, overdrawn, borrowedCash }

    @Test(arguments: CashSituation.allCases)
    func lowReservesOnlyTriggerRetrenchmentWhenCashIsDraining(situation: CashSituation) throws {
        let catalog = try ContentCatalog.loadBundled()
        let setup = SimulationEngine(state: Fixtures.newState(), systems: [], catalog: catalog)
        #expect(setup.applyNow(FoundAirlineCommand(
            airlineName: "Reserve Air", kind: .ai, homeAirport: "LHR",
            startingCash: .dollars(100_000_000), aiProfile: AIProfile(archetype: .lowCost))) == .applied)
        let id = try #require(setup.state.orderedAirlineIDs.first)
        #expect(setup.applyNow(BuyUsedAircraftCommand(buyer: id, type: "MR180", ageYears: 12)) == .applied)
        let aircraft = try #require(setup.state.fleet(of: id).first?.id)
        var state = setup.state
        let cash = Money.dollars(situation == .overdrawn ? -100_000 : 100_000)
        state.ledger.post(airline: id, category: .overhead,
                          amount: cash - state.ledger.balance(of: id),
                          at: state.clock.now, memo: "Low reserve fixture")
        state.finance.append(MonthlyStatement(year: 2029, month: 12, byCategory: [
            .ticketRevenue: Money.dollars(situation == .borrowedCash ? 500_000 : 2_000_000).cents,
            .overhead: Money.dollars(-1_000_000).cents,
            .loanPrincipal: Money.dollars(situation == .principalDrain ? -1_500_000 : 0).cents,
            .loanProceeds: Money.dollars(situation == .borrowedCash ? 10_000_000 : 0).cents
        ]), for: id, keeping: 12)
        let engine = SimulationEngine(state: state, systems: [CompetitorAISystem()], catalog: catalog)
        engine.advance(ticks: Fixtures.ticksPerDay * 7)
        #expect((engine.state.aircraft[aircraft] != nil) == (situation == .generating))
    }

    /// GAME_AUDIT_2026-10-18 §2.1: a hot rival route gained a round trip
    /// every decision up to 20 whatever was assigned, holding slots its one
    /// aeroplane could never use. Frequency now stays within the airframes'
    /// rotations plus the one-trip request that brings the next airframe,
    /// and anything above that is handed back.
    @Test func rivalFrequencyStaysWithinTheRotationsItCanFly() throws {
        let catalog = try ContentCatalog.loadBundled()
        let setup = SimulationEngine(state: Fixtures.newState(), systems: [], catalog: catalog)
        #expect(setup.applyNow(FoundAirlineCommand(
            airlineName: "Slot Hoard", kind: .ai, homeAirport: "ARN",
            startingCash: .dollars(400_000_000), aiProfile: AIProfile(archetype: .lowCost))) == .applied)
        let id = try #require(setup.state.orderedAirlineIDs.first)
        let spec = try #require(catalog.aircraftType("MR180"))
        // Three routes, one MR180 each: at capacity, one above, and at 20.
        var routes: [(RouteID, capacity: Int)] = []
        for (index, destination) in ["OSL", "CPH", "HEL"].enumerated() {
            #expect(setup.applyNow(BuyUsedAircraftCommand(buyer: id, type: "MR180",
                                                          ageYears: 4)) == .applied)
            let aircraft = try #require(setup.state.fleet(of: id).last).id
            let distance = try #require(catalog.distanceKm("ARN", AirportCode(destination)))
            let capacity = FlightSchedulingSystem.roundTripsPerAircraftPerDay(
                distanceKm: distance, spec: spec, ops: catalog.tuning.ops)
            try #require(capacity >= 1 && capacity + 1 < 20)
            let trips = [capacity, capacity + 1, 20][index]
            #expect(setup.applyNow(OpenRouteCommand(
                airline: id, origin: "ARN", destination: AirportCode(destination),
                dailyRoundTrips: trips, ticketPrice: .dollars(99))) == .applied)
            let route = try #require(setup.state.routes(of: id).last).id
            #expect(setup.applyNow(AssignAircraftToRouteCommand(
                airline: id, route: route, aircraftID: aircraft)) == .applied)
            routes.append((route, capacity))
        }
        var state = setup.state
        for (route, _) in routes {
            // Running full: every route is one the old rule would thicken.
            state.routes[route]?.stats = RouteStats(flightsCompleted: 100,
                                                    passengersCarried: 9_500,
                                                    seatsFlown: 10_000)
        }
        // One decision: the AI decides once every `decisionIntervalDays`.
        let engine = SimulationEngine(state: state, systems: [CompetitorAISystem()], catalog: catalog)
        engine.advance(ticks: Fixtures.ticksPerDay * catalog.tuning.ai.decisionIntervalDays)

        let trips = routes.map { engine.state.routes[$0.0]?.dailyRoundTrips }
        // At capacity and hot: one more trip, the request for an airframe.
        #expect(trips[0] == routes[0].capacity + 1)
        // Already asking: no further.
        #expect(trips[1] == routes[1].capacity + 1)
        // Twenty with one aeroplane: handed back to capacity plus one.
        #expect(trips[2] == routes[2].capacity + 1)
        #expect(engine.state.world.slotsHeld(by: id, at: "HEL")
                == Route.dailySlotMovements(roundTrips: routes[2].capacity + 1))
    }

    @Test func worldSetupFoundsDistinctCompetitors() throws {
        let (engine, player) = try AIFixtures.world(competitors: 5)
        let ais = engine.state.airlines.values.filter { $0.kind == .ai }
        #expect(ais.count == 5)
        #expect(Set(ais.map(\.name)).count == 5)
        #expect(Set(ais.map(\.homeAirport)).count == 5)
        #expect(ais.allSatisfy { $0.aiProfile != nil })
        #expect(ais.allSatisfy { $0.homeAirport != engine.state.airlines[player]!.homeAirport })
        // Each has its starter aircraft.
        for ai in ais {
            #expect(engine.state.fleet(of: ai.id).count == 1)
        }
    }

    @Test func aiOpensRoutesAndOperates() throws {
        let (engine, _) = try AIFixtures.world(competitors: 4)
        engine.advance(ticks: Fixtures.ticksPerDay * 60)
        let ais = engine.state.airlines.values.filter { $0.kind == .ai }
        var operating = 0
        for ai in ais {
            let routes = engine.state.routes(of: ai.id)
            if !routes.isEmpty { operating += 1 }
            for route in routes {
                #expect(route.ticketPrice > .zero)
            }
        }
        #expect(operating >= 3, "Most AIs should be flying within 60 days")
        // Revenue is actually flowing to AI airlines.
        let aiRevenue = engine.state.ledger.recent.contains {
            $0.category == .ticketRevenue
                && engine.state.airlines[$0.airline]?.kind == .ai
        }
        #expect(aiRevenue)
        #expect(engine.state.integrityViolations().isEmpty)
    }

    @Test func archetypesPriceDifferently() throws {
        let (engine, _) = try AIFixtures.world(competitors: 5)
        engine.advance(ticks: Fixtures.ticksPerDay * 90)
        var ratios: [AIArchetype: Double] = [:]
        for ai in engine.state.airlines.values where ai.kind == .ai {
            guard let profile = ai.aiProfile else { continue }
            let routes = engine.state.routes(of: ai.id)
            guard !routes.isEmpty else { continue }
            let avg = routes.map {
                $0.ticketPrice.asDouble / DemandSystem.referenceFare(
                    distanceKm: $0.distanceKm, tuning: engine.catalog.tuning.demand)
            }.reduce(0, +) / Double(routes.count)
            ratios[profile.archetype] = avg
        }
        if let lcc = ratios[.lowCost], let premium = ratios[.premium] {
            #expect(lcc < premium, "LCC \(lcc) should undercut premium \(premium)")
        }
    }

    @Test func aiRespondsToUndercutting() throws {
        // Player invades an AI market with a dumped fare; the AI must react
        // within a few decision cycles.
        let (engine, player) = try AIFixtures.world(competitors: 3)
        engine.advance(ticks: Fixtures.ticksPerDay * 45)
        // In route order, and one the player's MR180 can actually reach from
        // ARN: an aircraft that can never get to a route is refused now
        // (CORESIM-01), and picking from an unordered dictionary made the
        // attacked market differ from run to run.
        let catalog = engine.catalog
        let range = try #require(catalog.aircraftType("MR180")).rangeKm
        guard let aiRoute = engine.state.orderedRouteIDs.compactMap({ engine.state.routes[$0] })
            .first(where: { route in
                engine.state.airlines[route.airline]?.kind == .ai
                    && route.distanceKm <= range
                    && [route.origin, route.destination].contains {
                        (catalog.distanceKm("ARN", $0) ?? .max) <= range
                    }
            }) else {
            Issue.record("No AI route to attack"); return
        }
        let originalFare = aiRoute.ticketPrice
        _ = engine.applyNow(BuyUsedAircraftCommand(buyer: player, type: "MR180", ageYears: 5))
        let attacker = engine.state.aircraft.values.first {
            $0.owner == player && $0.assignedRoute == nil }!.id
        let dumped = Money(rounding: originalFare.asDouble * 0.6)
        let open = engine.applyNow(OpenRouteCommand(
            airline: player, origin: aiRoute.origin, destination: aiRoute.destination,
            dailyRoundTrips: 2, ticketPrice: dumped))
        guard open == .applied else { return } // slot-starved corner: skip
        let playerRoute = engine.state.routes.values.first {
            $0.airline == player
                && $0.sameMarket(origin: aiRoute.origin, destination: aiRoute.destination)
        }!.id
        #expect(engine.applyNow(AssignAircraftToRouteCommand(
            airline: player, route: playerRoute, aircraftID: attacker)) == .applied)

        engine.advance(ticks: Fixtures.ticksPerDay * 21) // ≥ 2 decision cycles
        let after = engine.state.routes[aiRoute.id]
        // The AI either cut its fare or (conceivably) closed the route.
        if let after {
            #expect(after.ticketPrice < originalFare,
                    "AI held \(after.ticketPrice.cents) vs original \(originalFare.cents)")
        }
    }

    @Test func healthyAIGrowsItsFleet() throws {
        let (engine, _) = try AIFixtures.world(competitors: 3)
        engine.advance(ticks: Fixtures.ticksPerYear * 2)
        let ais = engine.state.airlines.values.filter { $0.kind == .ai && $0.status == .active }
        // At least one competitor should have expanded beyond its starter.
        let grew = ais.contains { engine.state.fleet(of: $0.id).count > 1 }
        #expect(grew, "No AI grew in two years")
        // And none exceeded the fleet cap.
        for ai in ais {
            #expect(engine.state.fleet(of: ai.id).count
                    <= engine.catalog.tuning.ai.maxFleetPerAirline)
        }
    }

    @Test func longSimulationStaysHealthy() throws {
        // 3 years, 5 AI airlines + player: no corruption, no runaway, no
        // pathological world states (Master Prompt 10 long-run check).
        let (engine, _) = try AIFixtures.world(competitors: 5, seed: 1234)
        for _ in 0..<36 {
            engine.advance(ticks: Fixtures.ticksPerDay * 30)
            #expect(engine.state.integrityViolations().isEmpty)
        }
        // Live flight population stays bounded.
        #expect(engine.state.flights.count < 2000)
        // Balances are finite and sane (no runaway money printer).
        for airline in engine.state.airlines.values {
            let balance = engine.state.ledger.balance(of: airline.id)
            #expect(balance.cents > -100_000_000_000) // > -1B
            #expect(balance.cents < 10_000_000_000_000) // < 100B
        }
        // The market did SOMETHING: routes exist, flights completed.
        let totalCompleted = engine.state.routes.values
            .reduce(Int64(0)) { $0 + $1.stats.flightsCompleted }
        #expect(totalCompleted > 1000)
    }

    @Test func aiWorldIsDeterministic() throws {
        func run() throws -> UInt64 {
            let (engine, _) = try AIFixtures.world(competitors: 4, seed: 777)
            engine.advance(ticks: Fixtures.ticksPerDay * 200)
            return try engine.state.stateHash()
        }
        #expect(try run() == run())
    }

    @Test func aiPlaysByPlayerRules() throws {
        // No AI may hold negative-priced tickets, phantom aircraft, or
        // routes without slots — the validators they share with the player
        // make these impossible; this asserts the outcome after a year.
        let (engine, _) = try AIFixtures.world(competitors: 5)
        engine.advance(ticks: Fixtures.ticksPerYear)
        for route in engine.state.routes.values {
            #expect(route.ticketPrice > .zero)
            let held = engine.state.world.slotsHeld(by: route.airline, at: route.origin)
            #expect(held >= Route.dailySlotMovements(roundTrips: route.dailyRoundTrips))
        }
        for aircraft in engine.state.aircraft.values {
            #expect(engine.state.airlines[aircraft.owner] != nil)
        }
    }

    @Test func playerProfileRejected() throws {
        let catalog = try ContentCatalog.loadBundled()
        let engine = SimulationEngine(state: Fixtures.newState(),
                                      systems: [], catalog: catalog)
        guard case .rejected(let rejection) = engine.applyNow(FoundAirlineCommand(
            airlineName: "Cheater", kind: .player, homeAirport: "ARN",
            startingCash: .zero, aiProfile: AIProfile(archetype: .lowCost))) else {
            Issue.record("Expected rejection"); return
        }
        #expect(rejection.code == "airline.playerWithProfile")
    }
}
