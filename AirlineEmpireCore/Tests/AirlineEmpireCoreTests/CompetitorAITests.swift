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
        // Both must be flying by day 90, or the comparison tests nothing.
        let lcc = try #require(ratios[.lowCost], "the low-cost rival has no route")
        let premium = try #require(ratios[.premium], "the premium rival has no route")
        #expect(lcc < premium, "LCC \(lcc) should undercut premium \(premium)")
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
        try #require(open == .applied, "the attack route was refused: \(open)")
        let playerRoute = engine.state.routes.values.first {
            $0.airline == player
                && $0.sameMarket(origin: aiRoute.origin, destination: aiRoute.destination)
        }!.id
        #expect(engine.applyNow(AssignAircraftToRouteCommand(
            airline: player, route: playerRoute, aircraftID: attacker)) == .applied)

        engine.advance(ticks: Fixtures.ticksPerDay * 21) // ≥ 2 decision cycles
        // The AI either cut its fare or closed the route; holding the fare
        // on a route still open is the failure.
        if let after = engine.state.routes[aiRoute.id] {
            #expect(after.ticketPrice < originalFare,
                    "AI held \(after.ticketPrice.cents) vs original \(originalFare.cents)")
        } else {
            #expect(!engine.state.routes(of: aiRoute.airline).contains {
                $0.sameMarket(origin: aiRoute.origin, destination: aiRoute.destination)
            })
        }
    }

    // MARK: Pricing (core-rivals audit RIV-01, 04, 07)

    /// A rival on ARN–CPH with one MR180 at `rivalFareRatio` of the
    /// reference fare, and — optionally — the player on the same pair at
    /// `playerFareRatio`, with an all-premium cabin if asked. No other
    /// systems run: only the rival's decisions move anything.
    static func fareDuel(archetype: AIArchetype, rivalFareRatio: Double? = nil,
                         playerFareRatio: Double?, playerCabin: CabinClass = .economy)
        throws -> (state: GameState, catalog: ContentCatalog, rivalRoute: RouteID,
                   playerRoute: RouteID?, reference: Double) {
        let catalog = try ContentCatalog.loadBundled()
        let setup = SimulationEngine(state: Fixtures.newState(), systems: [], catalog: catalog)
        let profile = AIProfile(archetype: archetype)
        #expect(setup.applyNow(FoundAirlineCommand(
            airlineName: "Rival", kind: .ai, homeAirport: "ARN",
            startingCash: .dollars(200_000_000), aiProfile: profile)) == .applied)
        let rival = try #require(setup.state.orderedAirlineIDs.first)
        let distance = try #require(catalog.distanceKm("ARN", "CPH"))
        let reference = DemandSystem.referenceFare(distanceKm: distance,
                                                   tuning: catalog.tuning.demand)
        func fly(_ airline: AirlineID, fare: Double, cabin: CabinClass) throws -> RouteID {
            #expect(setup.applyNow(BuyUsedAircraftCommand(buyer: airline, type: "MR180",
                                                          ageYears: 4)) == .applied)
            let aircraft = try #require(setup.state.fleet(of: airline).last).id
            if cabin != .economy {
                let spec = try #require(catalog.aircraftType("MR180"))
                var configuration = AircraftConfiguration(capacity: spec.seats)
                configuration.setSeats(spec.seats, in: cabin, capacity: spec.seats)
                #expect(setup.applyNow(ConfigureAircraftCommand(
                    airline: airline, aircraftID: aircraft,
                    configuration: configuration)) == .applied)
            }
            #expect(setup.applyNow(OpenRouteCommand(
                airline: airline, origin: "ARN", destination: "CPH", dailyRoundTrips: 2,
                ticketPrice: Money(rounding: fare))) == .applied)
            let route = try #require(setup.state.routes(of: airline).last).id
            #expect(setup.applyNow(AssignAircraftToRouteCommand(
                airline: airline, route: route, aircraftID: aircraft)) == .applied)
            return route
        }
        let rivalRoute = try fly(rival, fare: reference * (rivalFareRatio ?? profile.priceFactor),
                                 cabin: .economy)
        var playerRoute: RouteID?
        if let playerFareRatio {
            #expect(setup.applyNow(FoundAirlineCommand(
                airlineName: "Player", kind: .player, homeAirport: "ARN",
                startingCash: .dollars(200_000_000))) == .applied)
            let player = try #require(setup.state.playerAirline).id
            playerRoute = try fly(player, fare: reference * playerFareRatio, cabin: playerCabin)
        }
        // A losing month on the books: the rival cannot grow, so every
        // decision reaches pricing instead of placing a new airframe (a
        // slot that places one is spent).
        var state = setup.state
        state.finance.append(MonthlyStatement(year: 2029, month: 12, byCategory: [
            .ticketRevenue: Money.dollars(1_000_000).cents,
            .overhead: Money.dollars(-1_100_000).cents,
        ]), for: rival, keeping: 12)
        return (state, catalog, rivalRoute, playerRoute, reference)
    }

    /// RIV-01: a cut was permanent — nothing ever raised a fare again, so
    /// undercutting a rival for one decision and leaving held it at its
    /// floor for good. It now climbs back, a step a decision, to its own
    /// archetype fare.
    @Test func aiRestoresFareAfterUndercutterLeaves() throws {
        let duel = try Self.fareDuel(archetype: .expansionist, playerFareRatio: 0.6)
        let engine = SimulationEngine(state: duel.state, systems: [CompetitorAISystem()],
                                      catalog: duel.catalog)
        engine.advance(ticks: Fixtures.ticksPerDay * 7)
        let cut = try #require(engine.state.routes[duel.rivalRoute]).ticketPrice.asDouble
        // The expansionist answers at 0.99 of the player, floored at 0.7.
        #expect(abs(cut - duel.reference * 0.7) < 0.01)

        let player = try #require(engine.state.playerAirline).id
        let playerRoute = try #require(duel.playerRoute)
        #expect(engine.applyNow(CloseRouteCommand(airline: player, route: playerRoute)) == .applied)
        engine.advance(ticks: Fixtures.ticksPerDay * 7)
        let first = try #require(engine.state.routes[duel.rivalRoute]).ticketPrice.asDouble
        // Gradually: one decision is one step, not the whole way.
        #expect(first > cut && first <= cut * (1 + CompetitorAISystem.fareRecoveryStep) + 0.01)

        engine.advance(ticks: Fixtures.ticksPerDay * 30)
        let target = duel.reference * AIProfile(archetype: .expansionist).priceFactor
        let restored = try #require(engine.state.routes[duel.rivalRoute]).ticketPrice.asDouble
        #expect(restored >= target * 0.97 && restored <= target + 0.01,
                "fare \(restored) vs the archetype's \(target)")
    }

    /// RIV-01, with the competitor still there but no longer cheap: the
    /// fare recovers to the archetype's answer to it, not past it.
    @Test func aiRecoversOnlyToItsAnswerWhileACompetitorStays() throws {
        let duel = try Self.fareDuel(archetype: .expansionist, playerFareRatio: 0.6)
        let engine = SimulationEngine(state: duel.state, systems: [CompetitorAISystem()],
                                      catalog: duel.catalog)
        engine.advance(ticks: Fixtures.ticksPerDay * 7)
        let player = try #require(engine.state.playerAirline).id
        let playerRoute = try #require(duel.playerRoute)
        #expect(engine.applyNow(SetRoutePriceCommand(
            airline: player, route: playerRoute,
            ticketPrice: Money(rounding: duel.reference * 0.9))) == .applied)
        engine.advance(ticks: Fixtures.ticksPerDay * 42)
        let fare = try #require(engine.state.routes[duel.rivalRoute]).ticketPrice.asDouble
        let answer = AIProfile(archetype: .expansionist)
            .priceResponse(referenceFare: duel.reference, competitorFare: duel.reference * 0.9)
        #expect(abs(fare - answer) < 0.02 * answer, "fare \(fare) vs answer \(answer)")
    }

    /// RIV-04: the undercut is judged as the demand engine prices it —
    /// fare times cabin yield. An all-business player cabin at 0.8 of the
    /// rival's ticket price is the dearer offer, and is not answered; the
    /// same fare in economy is.
    @Test(arguments: [CabinClass.business, .economy])
    func undercutIsJudgedOnCabinYield(cabin: CabinClass) throws {
        let ratio = AIProfile(archetype: .expansionist).priceFactor * 0.8
        let duel = try Self.fareDuel(archetype: .expansionist, playerFareRatio: ratio,
                                     playerCabin: cabin)
        let playerRouteID = try #require(duel.playerRoute)
        let playerRoute = try #require(duel.state.routes[playerRouteID])
        let yield = DemandSystem.cabinYield(route: playerRoute, state: duel.state,
                                            catalog: duel.catalog)
        let before = try #require(duel.state.routes[duel.rivalRoute]).ticketPrice
        let engine = SimulationEngine(state: duel.state, systems: [CompetitorAISystem()],
                                      catalog: duel.catalog)
        engine.advance(ticks: Fixtures.ticksPerDay * 14)
        let after = try #require(engine.state.routes[duel.rivalRoute]).ticketPrice
        if cabin == .economy {
            #expect(after < before)
        } else {
            try #require(yield * 0.8 > 1, "the cabin must make the player the dearer offer")
            #expect(after == before)
        }
    }

    /// RIV-07: the premium answer `max(1.1 × ref, 1.15 × competitor)` is
    /// above its own 1.25 × ref for a competitor at 1.09 × ref; an answer
    /// to an undercut must never be a fare rise.
    @Test func premiumNeverRaisesItsFareToAnswerAnUndercut() throws {
        let duel = try Self.fareDuel(archetype: .premium, playerFareRatio: 1.09)
        let profile = AIProfile(archetype: .premium)
        #expect(profile.priceResponse(referenceFare: duel.reference,
                                      competitorFare: duel.reference * 1.09)
                > duel.reference * profile.priceFactor)
        let before = try #require(duel.state.routes[duel.rivalRoute]).ticketPrice
        let engine = SimulationEngine(state: duel.state, systems: [CompetitorAISystem()],
                                      catalog: duel.catalog)
        engine.advance(ticks: Fixtures.ticksPerDay * 14)
        let after = try #require(engine.state.routes[duel.rivalRoute]).ticketPrice
        #expect(after <= before)
    }

    // MARK: Network (RIV-02, 03, 05, 08, 09, 12)

    /// A rival at ARN with one MR180 per destination, each route at its
    /// airframes' rotation capacity plus `extraTrips`, plus `idle` spare
    /// MR180s at home.
    static func network(_ destinations: [AirportCode], archetype: AIArchetype = .lowCost,
                        extraTrips: Int = 0, idle: Int = 0, cash: Money = .dollars(400_000_000))
        throws -> (setup: SimulationEngine, airline: AirlineID,
                   routes: [(id: RouteID, capacity: Int)]) {
        let catalog = try ContentCatalog.loadBundled()
        let setup = SimulationEngine(state: Fixtures.newState(), systems: [], catalog: catalog)
        #expect(setup.applyNow(FoundAirlineCommand(
            airlineName: "Network Air", kind: .ai, homeAirport: "ARN",
            startingCash: cash, aiProfile: AIProfile(archetype: archetype))) == .applied)
        let id = try #require(setup.state.orderedAirlineIDs.first)
        let spec = try #require(catalog.aircraftType("MR180"))
        var routes: [(RouteID, Int)] = []
        for destination in destinations {
            #expect(setup.applyNow(BuyUsedAircraftCommand(buyer: id, type: "MR180",
                                                          ageYears: 4)) == .applied)
            let aircraft = try #require(setup.state.fleet(of: id).last).id
            let distance = try #require(catalog.distanceKm("ARN", destination))
            let capacity = FlightSchedulingSystem.roundTripsPerAircraftPerDay(
                distanceKm: distance, spec: spec, ops: catalog.tuning.ops)
            #expect(setup.applyNow(OpenRouteCommand(
                airline: id, origin: "ARN", destination: destination,
                dailyRoundTrips: capacity + extraTrips, ticketPrice: .dollars(99))) == .applied)
            let route = try #require(setup.state.routes(of: id).last).id
            #expect(setup.applyNow(AssignAircraftToRouteCommand(
                airline: id, route: route, aircraftID: aircraft)) == .applied)
            routes.append((route, capacity))
        }
        for _ in 0..<idle {
            #expect(setup.applyNow(BuyUsedAircraftCommand(buyer: id, type: "MR180",
                                                          ageYears: 4)) == .applied)
        }
        return (setup, id, routes)
    }

    /// RIV-02: frequency and the hot-route test read the recent load
    /// factor. A route whose lifetime says 0.95 but whose last month ran at
    /// 0.5 is not thickened and gets no spare airframe; one whose lifetime
    /// says 0.6 but whose last month ran at 0.95 gains its rotation.
    @Test func frequencyFollowsTheRecentLoadFactorNotTheLifetimeOne() throws {
        let fixture = try Self.network(["CPH", "OSL"], idle: 1)
        var state = fixture.setup.state
        let (cooled, heated) = (fixture.routes[0], fixture.routes[1])
        state.routes[cooled.id]?.stats = RouteStats(flightsCompleted: 100,
                                                    passengersCarried: 9_500, seatsFlown: 10_000)
        state.routes[cooled.id]?.economicsLastMonth = RouteMonthEconomics(
            revenueCents: 1, passengers: 2_500, seatsFlown: 5_000)
        state.routes[heated.id]?.stats = RouteStats(flightsCompleted: 100,
                                                    passengersCarried: 6_000, seatsFlown: 10_000)
        state.routes[heated.id]?.economicsLastMonth = RouteMonthEconomics(
            revenueCents: 1, passengers: 4_750, seatsFlown: 5_000)
        #expect(CompetitorAISystem.recentLoadFactor(of: state.routes[cooled.id]!) == 0.5)
        let catalog = fixture.setup.catalog
        let engine = SimulationEngine(state: state, systems: [CompetitorAISystem()], catalog: catalog)
        // Two decisions: the first places the idle airframe (a slot that
        // places one is spent), the second tunes the network.
        engine.advance(ticks: Fixtures.ticksPerDay * catalog.tuning.ai.decisionIntervalDays * 2)

        let cooledAfter = try #require(engine.state.routes[cooled.id])
        #expect(cooledAfter.dailyRoundTrips == cooled.capacity)
        #expect(cooledAfter.assignedAircraft.count == 1)
        #expect(engine.state.routes[heated.id]?.dailyRoundTrips == heated.capacity + 1)
    }

    /// RIV-08: an idle airframe goes to the first hot route *it can serve*.
    /// The first hot route used to be picked before asking whether this
    /// airframe could fly it, and a second one it could was skipped.
    @Test func idleAirframeSkipsAHotRouteItCannotServe() throws {
        let fixture = try Self.network([], idle: 1)
        let (setup, id) = (fixture.setup, fixture.airline)
        let catalog = setup.catalog
        let spec = try #require(catalog.aircraftType("MR180"))
        // A hot pair beyond an MR180's range, opened first so it is the
        // first hot route in route order.
        let far = try #require(catalog.orderedAirportCodes.first { code in
            (catalog.distanceKm("ARN", code) ?? 0) > spec.rangeKm
                && (catalog.distanceKm("ARN", code) ?? .max) < 9_000
        })
        #expect(setup.applyNow(OpenRouteCommand(
            airline: id, origin: "ARN", destination: far,
            dailyRoundTrips: 1, ticketPrice: .dollars(600))) == .applied)
        let farRoute = try #require(setup.state.routes(of: id).last).id
        // Then a near one, flown at capacity plus the one-trip request.
        #expect(setup.applyNow(BuyUsedAircraftCommand(buyer: id, type: "MR180",
                                                      ageYears: 4)) == .applied)
        let flying = try #require(setup.state.fleet(of: id).last).id
        let capacity = FlightSchedulingSystem.roundTripsPerAircraftPerDay(
            distanceKm: try #require(catalog.distanceKm("ARN", "CPH")), spec: spec,
            ops: catalog.tuning.ops)
        #expect(setup.applyNow(OpenRouteCommand(
            airline: id, origin: "ARN", destination: "CPH",
            dailyRoundTrips: capacity + 1, ticketPrice: .dollars(99))) == .applied)
        let nearRoute = try #require(setup.state.routes(of: id).last).id
        #expect(setup.applyNow(AssignAircraftToRouteCommand(
            airline: id, route: nearRoute, aircraftID: flying)) == .applied)
        try #require(setup.state.routes(of: id).map(\.id) == [farRoute, nearRoute])

        var state = setup.state
        let hot = RouteStats(flightsCompleted: 100, passengersCarried: 9_500, seatsFlown: 10_000)
        state.routes[farRoute]?.stats = hot
        state.routes[nearRoute]?.stats = hot
        let engine = SimulationEngine(state: state, systems: [CompetitorAISystem()], catalog: catalog)
        engine.advance(ticks: Fixtures.ticksPerDay * catalog.tuning.ai.decisionIntervalDays)
        #expect(engine.state.routes[nearRoute]?.assignedAircraft.count == 2)
    }

    /// RIV-05: a rival route left with no aircraft is closed, and its slots
    /// handed back, instead of holding them for good.
    @Test func emptiedRivalRouteIsClosedAndItsSlotsReleased() throws {
        let fixture = try Self.network(["CPH", "OSL"])
        let emptied = fixture.routes[0].id
        let aircraft = try #require(fixture.setup.state.routes[emptied]?.assignedAircraft.first)
        #expect(fixture.setup.applyNow(UnassignAircraftCommand(
            airline: fixture.airline, aircraftID: aircraft)) == .applied)
        #expect(fixture.setup.applyNow(SellAircraftCommand(
            seller: fixture.airline, aircraftID: aircraft)) == .applied)
        let catalog = fixture.setup.catalog
        let engine = SimulationEngine(state: fixture.setup.state, systems: [CompetitorAISystem()],
                                      catalog: catalog)
        engine.advance(ticks: Fixtures.ticksPerDay * catalog.tuning.ai.decisionIntervalDays)
        #expect(engine.state.routes[emptied] == nil)
        #expect(engine.state.world.slotsHeld(by: fixture.airline, at: "CPH") == 0)
        #expect(engine.state.routes[fixture.routes[1].id] != nil)
    }

    /// RIV-09: the trip above capacity asks for another airframe; while the
    /// airline cannot grow (here: a losing month) it is handed back.
    @Test func unanswerableAircraftRequestIsHandedBack() throws {
        let fixture = try Self.network(["CPH"], extraTrips: 1)
        var state = fixture.setup.state
        state.finance.append(MonthlyStatement(year: 2029, month: 12, byCategory: [
            .ticketRevenue: Money.dollars(1_000_000).cents,
            .overhead: Money.dollars(-2_000_000).cents,
        ]), for: fixture.airline, keeping: 12)
        let catalog = fixture.setup.catalog
        let engine = SimulationEngine(state: state, systems: [CompetitorAISystem()], catalog: catalog)
        engine.advance(ticks: Fixtures.ticksPerDay * catalog.tuning.ai.decisionIntervalDays)
        let capacity = fixture.routes[0].capacity
        #expect(engine.state.routes[fixture.routes[0].id]?.dailyRoundTrips == capacity)
        #expect(engine.state.world.slotsHeld(by: fixture.airline, at: "CPH")
                == Route.dailySlotMovements(roundTrips: capacity))
    }

    /// RIV-12: a close refused because a flight is still in the air drops
    /// the route to one rotation, and is retried the next day rather than
    /// at the next weekly decision.
    @Test func refusedClosureIsRetriedTheNextDay() throws {
        let fixture = try Self.network(["CPH"], extraTrips: -1)
        let routeID = fixture.routes[0].id
        var state = fixture.setup.state
        state.ledger.post(airline: fixture.airline, category: .overhead,
                          amount: Money.dollars(100_000) - state.ledger.balance(of: fixture.airline),
                          at: state.clock.now, memo: "Low reserve fixture")
        // Distressed: little cash, a losing month; the route lost money.
        state.finance.append(MonthlyStatement(year: 2029, month: 12, byCategory: [
            .ticketRevenue: Money.dollars(1_000_000).cents,
            .overhead: Money.dollars(-3_000_000).cents,
        ]), for: fixture.airline, keeping: 12)
        state.routes[routeID]?.economicsLastMonth = RouteMonthEconomics(
            revenueCents: 100_000, fuelCents: 500_000)
        let route = try #require(state.routes[routeID])
        let aircraft = try #require(route.assignedAircraft.first)
        let flightID = state.meta.idAllocator.allocateFlightID()
        var flight = Flight(id: flightID, route: routeID, aircraft: aircraft, kind: .revenue,
                            from: "ARN", to: "CPH", distanceKm: route.distanceKm,
                            flightMinutes: 60, scheduledDeparture: state.clock.now)
        flight.phase = .enRoute(actualDeparture: state.clock.now)
        state.flights[flightID] = flight
        try #require(route.dailyRoundTrips > 1)

        let catalog = fixture.setup.catalog
        var engine = SimulationEngine(state: state, systems: [CompetitorAISystem()], catalog: catalog)
        var days = 0
        while engine.state.routes[routeID]?.dailyRoundTrips != 1,
              days < catalog.tuning.ai.decisionIntervalDays {
            engine.advance(ticks: Fixtures.ticksPerDay); days += 1
        }
        // Refused, and down to one rotation meanwhile.
        #expect(engine.state.routes[routeID]?.dailyRoundTrips == 1)
        // The flight lands; the next day — not the next decision — closes it.
        var landed = engine.state
        landed.flights[flightID] = nil
        engine = SimulationEngine(state: landed, systems: [CompetitorAISystem()], catalog: catalog)
        engine.advance(ticks: Fixtures.ticksPerDay)
        #expect(engine.state.routes[routeID] == nil)
    }

    /// RIV-03: no rival keeps an airframe it has nowhere to fly. Over two
    /// years of the five-rival world, no operational AI airframe stays
    /// unassigned for more than sixty consecutive days. The audit measured
    /// TerraLink's leased AV90 idle at Jakarta for over three years.
    @Test func rivalNeverHoldsAnUnplaceableAirframe() throws {
        let (engine, _) = try AIFixtures.world(competitors: 5)
        var idleSince: [AircraftID: Int] = [:]
        var longest = (days: 0, aircraft: "")
        for day in 1...(2 * Int(GameCalendar.daysPerYear)) {
            engine.advance(ticks: Fixtures.ticksPerDay)
            let state = engine.state
            for aircraft in state.orderedAircraftIDs.compactMap({ state.aircraft[$0] }) {
                guard let airline = state.airlines[aircraft.owner], airline.kind == .ai,
                      airline.status == .active, aircraft.isOperational,
                      aircraft.assignedRoute == nil else {
                    idleSince[aircraft.id] = nil; continue
                }
                let since = idleSince[aircraft.id] ?? day
                idleSince[aircraft.id] = since
                if day - since > longest.days {
                    longest = (day - since, "\(aircraft.typeCode) of \(airline.name) at \(aircraft.location)")
                }
            }
        }
        #expect(longest.days <= 60, "idle \(longest.days) days: \(longest.aircraft)")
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
