import Foundation
import Testing
@testable import AirlineEmpireCore

/// The map's read model (docs/MAP_ARCHITECTURE.md).
///
/// A map is the one screen where a wrong number is invisible — a dot in the
/// wrong place looks exactly like a dot in the right place. So everything the
/// renderer will draw is classified here, in Core, and asserted against the
/// simulation it claims to describe: an airport's tier, a route's health, a
/// flight's progress along its arc, an event's reach, and which markets are
/// worth showing a player who has none.
@Suite("Map presentation model")
struct MapPresentationTests {

    private func world(seed: UInt64 = 5150, competitors: Int = 3) async throws
        -> (GameSession, AirlineID, ContentCatalog) {
        let catalog = try ContentCatalog.loadBundled()
        let session = GameSession(state: Fixtures.newState(seed: seed),
                                  systems: GamePipeline.standard(),
                                  catalog: catalog)
        _ = await session.submit(FoundAirlineCommand(
            airlineName: "Cartograph Air", kind: .player, homeAirport: "ARN",
            startingCash: Money.dollars(300_000_000)))
        let player = try #require(await session.snapshot.playerAirline).id
        await session.populateStandardWorld(competitors: competitors)
        return (session, player, catalog)
    }

    /// A player flying a handful of routes out of home.
    private func flyingWorld(seed: UInt64 = 5150, routes: Int = 3) async throws
        -> (GameSession, AirlineID, ContentCatalog) {
        let (session, player, catalog) = try await world(seed: seed)
        for _ in 0..<routes {
            _ = await session.submit(BuyUsedAircraftCommand(
                buyer: player, type: "MR180", ageYears: 5))
        }
        var state = await session.snapshot
        let fleet = state.fleet(of: player).map(\.id)
        let targets = state.marketOpportunities(catalog: catalog, limit: routes)
        for (index, market) in targets.enumerated() where index < fleet.count {
            _ = await session.submit(OpenRouteCommand(
                airline: player, origin: market.origin,
                destination: market.destination, dailyRoundTrips: 2,
                ticketPrice: market.referenceFare))
            state = await session.snapshot
            if let route = state.routes(of: player).last {
                _ = await session.submit(AssignAircraftToRouteCommand(
                    airline: player, route: route.id, aircraftID: fleet[index]))
            }
        }
        await session.advance(ticks: Fixtures.ticksPerDay * 5)
        return (session, player, catalog)
    }

    // MARK: - Airports

    @Test("Every airport in the content pack reaches the map exactly once")
    func everyAirportIsDrawn() async throws {
        let (session, _, catalog) = try await world()
        let model = await session.snapshot.mapModel(catalog: catalog)
        #expect(model.airports.count == catalog.orderedAirportCodes.count)
        #expect(Set(model.airports.map(\.code)).count == model.airports.count)
    }

    /// The tiering exists so the map can draw a hierarchy. A classification
    /// that puts everything in one bucket would render exactly the flat field
    /// of identical dots this model was built to replace.
    @Test("Airport tiers are a real hierarchy, not one bucket")
    func tiersAreDistributed() async throws {
        let (session, _, catalog) = try await world()
        let model = await session.snapshot.mapModel(catalog: catalog)
        let byTier = Dictionary(grouping: model.airports, by: \.tier)
        #expect(byTier.keys.count >= 3)
        // No tier may swallow the world.
        for (_, group) in byTier {
            #expect(group.count < model.airports.count)
        }
        // The ordering has to mean something — but *not* on catchment alone,
        // which is what this test used to assert and what the tiering used to
        // do. Frankfurt's metro is a twentieth of Tokyo's and its airport is
        // one of the busiest on earth; ranking it under Gothenburg was the
        // defect (AE-033 §6.11), so "a bigger city is never a lower tier" is
        // now false by design and asserting it would pin the bug back.
        //
        // What must hold is monotonicity in the thing the tiering actually
        // reads: with the same runway class, an airport that is at least as
        // big in *both* claims — its city and its own capacity — can never
        // land in a lower tier than one that is smaller in both.
        // Capacity and runway live on the spec, not on the read model, so the
        // pairing is built here rather than widening `MapAirport` for a test.
        typealias Peer = (tier: MapModel.AirportTier, prominence: Double,
                          slots: Int, code: AirportCode)
        var peers: [Peer] = []
        for airport in model.airports {
            guard let spec = catalog.airports[airport.code] else { continue }
            peers.append((airport.tier, airport.prominence,
                          spec.slotCapacityPerDay, airport.code))
        }
        for a in peers {
            guard let specA = catalog.airports[a.code] else { continue }
            for b in peers where a.prominence >= b.prominence && a.slots >= b.slots {
                guard let specB = catalog.airports[b.code],
                      specA.runwayClass == specB.runwayClass else { continue }
                #expect(a.tier >= b.tier, """
                    \(a.code.raw) is at least as large as \(b.code.raw) on both                     catchment and capacity, with the same runway, yet sits in a                     lower tier.
                    """)
            }
        }
    }

    @Test("Home, hubs and competitor presence are marked from real state")
    func presenceIsMarked() async throws {
        let (session, player, catalog) = try await flyingWorld()
        let state = await session.snapshot
        let model = state.mapModel(catalog: catalog)

        let home = try #require(model.airports.first { $0.isPlayerHome })
        #expect(home.code == state.airlines[player]?.homeAirport)
        #expect(model.airports.filter(\.isPlayerHome).count == 1)
        #expect(model.playerHome == home.code)

        // Served airports match the routes exactly.
        let servedByModel = Set(model.airports.filter(\.servedByPlayer).map(\.code))
        var servedByState = Set<AirportCode>()
        for route in state.routes(of: player) {
            servedByState.insert(route.origin)
            servedByState.insert(route.destination)
        }
        #expect(servedByModel == servedByState)

        // Home is a hub once three routes touch it, and not before.
        #expect(home.isPlayerHub == (home.playerRouteCount >= 3))

        // Somebody else is out there.
        #expect(model.airports.contains { $0.competitorHubCount > 0 })
        #expect(model.airports.allSatisfy { $0.slotPressure >= 0 && $0.slotPressure <= 1 })
    }

    // MARK: - Routes

    @Test("A route with no aircraft reads as grounded, not as unprofitable")
    func groundedOutranksMoney() async throws {
        let (session, player, catalog) = try await world()
        let state = await session.snapshot
        let market = try #require(state.marketOpportunities(catalog: catalog,
                                                            limit: 1).first)
        _ = await session.submit(OpenRouteCommand(
            airline: player, origin: market.origin, destination: market.destination,
            dailyRoundTrips: 2, ticketPrice: market.referenceFare))
        let model = await session.snapshot.mapModel(catalog: catalog)
        let route = try #require(model.routes.first { $0.isPlayer })
        #expect(route.health == .grounded)
    }

    @Test("Route health tracks the simulation's own figures")
    func healthMatchesTheRoute() async throws {
        let (session, player, catalog) = try await flyingWorld(seed: 5151)
        let state = await session.snapshot
        let model = state.mapModel(catalog: catalog)
        for mapRoute in model.routes where mapRoute.isPlayer {
            let route = try #require(state.routes[mapRoute.id])
            #expect(mapRoute.loadFactor == route.stats.loadFactor)
            #expect(mapRoute.origin == route.origin)
            #expect(mapRoute.destination == route.destination)
            if route.assignedAircraft.isEmpty {
                #expect(mapRoute.health == .grounded)
            } else {
                #expect(mapRoute.health != .grounded)
            }
        }
        _ = player
    }

    /// Arcs must actually join the airports they claim to join, or routes
    /// float free of the map.
    @Test("Every arc starts and ends on its own airports")
    func arcsConnectTheirAirports() async throws {
        let (session, _, catalog) = try await flyingWorld(seed: 5152)
        let model = await session.snapshot.mapModel(catalog: catalog)
        #expect(!model.routes.isEmpty)
        for route in model.routes {
            let first = try #require(route.arc.first)
            let last = try #require(route.arc.last)
            #expect(abs(first.x - route.from.x) < 1e-9)
            #expect(abs(first.y - route.from.y) < 1e-9)
            #expect(abs(last.x - route.to.x) < 1e-9)
            #expect(abs(last.y - route.to.y) < 1e-9)
            #expect(route.arc.count >= 2)
            // And every waypoint is inside the map, or the projection will
            // draw a line off the edge of the world.
            for point in route.arc {
                #expect(point.x >= 0 && point.x <= 1)
                #expect(point.y >= 0 && point.y <= 1)
            }
        }
    }

    // MARK: - The sun

    /// The city lights and the terminator read the same sun (AE-047). These
    /// hold that answer to facts about the actual sky, because the failure
    /// this prevents is invisible in code review and obvious on screen: lights
    /// burning on the daylight side of the map's own night.
    @Suite("Solar geometry")
    struct SolarGeometryTests {
        private func date(month: Int, day: Int, hour: Int, minute: Int = 0) -> GameDate {
            GameDate(year: 2030, month: month, day: day, hour: hour,
                     minute: minute, weekday: .monday, season: .winter)
        }

        @Test("The sun is directly overhead at the subsolar point")
        func noonIsNotDark() {
            for hour in stride(from: 0, to: 24, by: 3) {
                let when = date(month: 6, day: 15, hour: hour)
                let overhead = Coordinate(
                    latitude: SolarGeometry.declination(when) * 180 / .pi,
                    longitude: SolarGeometry.subsolarLongitude(when))
                #expect(abs(SolarGeometry.elevation(at: overhead, date: when) - 90) < 0.01)
                #expect(SolarGeometry.darkness(at: overhead, date: when) == 0)
            }
        }

        @Test("The far side of the world from the sun is fully dark")
        func midnightIsFullyDark() {
            let when = date(month: 3, day: 21, hour: 12)
            let antipode = Coordinate(
                latitude: -SolarGeometry.declination(when) * 180 / .pi,
                longitude: SolarGeometry.subsolarLongitude(when) - 180)
            #expect(SolarGeometry.elevation(at: antipode, date: when) < -80)
            #expect(SolarGeometry.darkness(at: antipode, date: when) == 1)
        }

        /// The one that matters for the map: the terminator polygon is drawn
        /// where the sun's elevation is zero, and the lights fade in from the
        /// same zero. If these ever disagree, cities light up in daylight.
        @Test("Darkness begins exactly at the terminator the map draws")
        func lightsAgreeWithTheTerminator() {
            let when = date(month: 9, day: 6, hour: 18, minute: 30)
            let declination = SolarGeometry.declination(when)
            let subsolar = SolarGeometry.subsolarLongitude(when)
            for step in 0..<24 {
                let longitude = -180.0 + Double(step) * 15
                // The same construction `MapRenderCache.nightPolygons` uses
                // for its boundary latitude at this longitude.
                let latitude = atan(-cos((longitude - subsolar) * .pi / 180)
                                    / tan(declination == 0 ? 1e-6 : declination))
                    * 180 / .pi
                guard abs(latitude) < 85 else { continue }
                let onTheLine = Coordinate(latitude: latitude, longitude: longitude)
                #expect(abs(SolarGeometry.elevation(at: onTheLine, date: when)) < 0.5)
                #expect(SolarGeometry.darkness(at: onTheLine, date: when) < 0.05)
            }
        }

        @Test("A place on the equator gets a day and a night")
        func everywhereGetsBoth() {
            let place = Coordinate(latitude: 0, longitude: 18)
            var lit = 0, dark = 0
            for hour in 0..<24 {
                let value = SolarGeometry.darkness(at: place,
                                                   date: date(month: 6, day: 1, hour: hour))
                if value == 0 { lit += 1 }
                if value == 1 { dark += 1 }
            }
            #expect(lit >= 8, "the equator saw \(lit) fully lit hours in a day")
            #expect(dark >= 8, "the equator saw \(dark) fully dark hours in a day")
        }
    }

    // MARK: - Flights

    @Test("Flights carry the progress and duration the renderer interpolates from")
    func flightsCarryProgress() async throws {
        let (session, _, catalog) = try await flyingWorld(seed: 5153)
        await session.advance(ticks: Fixtures.ticksPerDay * 3)
        let state = await session.snapshot
        let model = state.mapModel(catalog: catalog)
        for flight in model.flights {
            #expect(flight.progress >= 0 && flight.progress <= 1)
            #expect(flight.flightMinutes > 0)
            let real = try #require(state.flights[flight.id])
            #expect(flight.route == real.route)
            #expect(flight.aircraft == real.aircraft)
            #expect(flight.origin == real.from)
            #expect(flight.destination == real.to)
            #expect(flight.flightMinutes == real.flightMinutes)
            // A parked aircraft is at one end or the other, and which one is
            // the whole of BUG-060: before the leg it waits at the origin,
            // after it, it sits where it landed. This assertion used to read
            // `progress == 0` for every parked flight, which is what let a
            // turnaround be drawn at the airport it had taken off from.
            if !flight.airborne {
                switch real.phase {
                case .boarding: #expect(flight.progress == 0)
                case .turnaround: #expect(flight.progress == 1)
                default: Issue.record("a parked flight was neither boarding nor turning around")
                }
            }
        }
    }

    /// BUG-060. `.turnaround` is the phase *after* arrival — `FlightOpsSystem`
    /// sets it when the aircraft is on the ground at the far end — and the map
    /// placed it at `origin` for the whole turn. On a 42-minute turn that is
    /// an aeroplane drawn at the wrong airport for 42 game-minutes, every
    /// rotation, for every airline on the map.
    @Test("An aircraft turning around sits at the airport it landed at")
    func turnaroundAircraftSitAtTheirDestination() async throws {
        let (session, _, catalog) = try await flyingWorld(seed: 5157)
        var seen = 0
        // Turnarounds are a minority of a fleet's minutes, so this walks a
        // few days rather than trusting one snapshot to contain one.
        for _ in 0..<8 {
            await session.advance(ticks: Fixtures.ticksPerDay / 4)
            let state = await session.snapshot
            let model = state.mapModel(catalog: catalog)
            for drawn in model.flights {
                guard let real = state.flights[drawn.id],
                      case .turnaround = real.phase,
                      let destination = catalog.airport(real.to) else { continue }
                seen += 1
                let expected = MapPoint(coordinate: destination.coordinate)
                #expect(abs(drawn.position.x - expected.x) < 0.0001)
                #expect(abs(drawn.position.y - expected.y) < 0.0001)
                #expect(drawn.destination == real.to)
            }
        }
        #expect(seen > 0, "no flight turned around in two game days — the test proved nothing")
    }

    /// Everything the map's flight tracker reads, held to the flight it came
    /// from (AE-046). A tracker that says 148 aboard when the ledger paid for
    /// 96 is worse than one that says nothing.
    @Test("A drawn flight carries its own passengers, distance and arrival")
    func flightsCarryTheirOwnFacts() async throws {
        let (session, _, catalog) = try await flyingWorld(seed: 5158)
        var checked = 0
        // Walked rather than sampled: a single snapshot can land at an hour
        // when the whole fleet is between rotations and no flight exists —
        // which is how the first version of this test passed while asserting
        // nothing at all.
        for _ in 0..<8 {
            await session.advance(ticks: Fixtures.ticksPerDay / 4)
            let state = await session.snapshot
            let model = state.mapModel(catalog: catalog)
            for drawn in model.flights {
                let real = try #require(state.flights[drawn.id])
                checked += 1
                #expect(drawn.passengers == real.passengers)
                #expect(drawn.distanceKm == real.distanceKm)
                // A ferry carries nobody, by definition (FlightKind.ferry).
                if drawn.isFerry { #expect(drawn.passengers == 0) }
                let expected: SimTime
                if case .enRoute(let actualDeparture) = real.phase {
                    expected = actualDeparture + .minutes(real.flightMinutes)
                } else {
                    expected = real.departureTime + .minutes(real.flightMinutes)
                }
                #expect(drawn.arrival == expected)
                // An on-time flight never carries an excuse.
                if drawn.delayMinutes == 0 { #expect(drawn.delayContext == nil) }
            }
        }
        #expect(checked > 0, "no flight was drawn in two game days — the test proved nothing")
    }

    /// The delay context is *derived* — the ops system does not record which
    /// disruption draw a flight lost — so the contract it must keep is
    /// narrow: it names a condition that is genuinely true right now, at an
    /// end of this flight, and only for a flight that is genuinely late.
    @Test("A late flight under a storm is told which storm")
    func lateFlightsNameTheWeatherOverThem() async throws {
        let (session, _, catalog) = try await flyingWorld(seed: 5159)
        await session.advance(ticks: Fixtures.ticksPerDay)
        var state = await session.snapshot
        // Engineered rather than waited for: storms are seeded and rare, and
        // a test that waits for one is a test that usually proves nothing.
        let target = try #require(state.orderedFlightIDs.compactMap {
            state.flights[$0]
        }.first { $0.phase != .scheduled })
        let region = try #require(catalog.airport(target.to)?.region)
        let now = state.clock.now
        state.world.activeEvents.append(WorldEvent(
            id: 9_001, kind: .storm(region: region),
            beginsAt: SimTime(rawMinutes: max(0, now.rawMinutes - 60)),
            endsAt: now + .minutes(600),
            severity: 0.7))
        // Make it late the way the ops system does: push the departure past
        // the schedule.
        state.flights[target.id]?.departureTime = target.scheduledDeparture + .minutes(45)

        let model = state.mapModel(catalog: catalog)
        let drawn = try #require(model.flights.first { $0.id == target.id })
        #expect(drawn.delayMinutes == 45)
        #expect(drawn.delayContext == .storm(region: region, severity: 0.7))
    }

    /// The bug this guards: a marker left behind after its flight ended, or a
    /// marker for a flight that has not started. Both put an aircraft on the
    /// map that is not there.
    @Test("Only live flights appear, and every one of them still exists")
    func noGhostFlights() async throws {
        let (session, _, catalog) = try await flyingWorld(seed: 5154)
        for _ in 0..<6 {
            await session.advance(ticks: Fixtures.ticksPerDay)
            let state = await session.snapshot
            let model = state.mapModel(catalog: catalog)
            for flight in model.flights {
                let real = try #require(state.flights[flight.id])
                if case .scheduled = real.phase {
                    Issue.record("a scheduled flight was drawn on the map")
                }
            }
            let drawn = Set(model.flights.map(\.id))
            let live = Set(state.orderedFlightIDs.filter { id in
                guard let flight = state.flights[id] else { return false }
                if case .scheduled = flight.phase { return false }
                return true
            })
            #expect(drawn == live)
        }
    }

    /// A flight's marker must sit on its own arc, or aircraft appear to fly
    /// routes they are not on.
    @Test("An airborne flight sits on the great circle between its airports")
    func flightsSitOnTheirArc() async throws {
        let (session, _, catalog) = try await flyingWorld(seed: 5155)
        await session.advance(ticks: Fixtures.ticksPerDay * 2)
        let state = await session.snapshot
        let model = state.mapModel(catalog: catalog)
        for flight in model.flights where flight.airborne {
            let from = try #require(catalog.airport(flight.origin)).coordinate
            let to = try #require(catalog.airport(flight.destination)).coordinate
            let expected = MapPoint(coordinate: MapMath.greatCirclePoint(
                from: from, to: to, fraction: flight.progress))
            #expect(abs(flight.position.x - expected.x) < 1e-6)
            #expect(abs(flight.position.y - expected.y) < 1e-6)
        }
    }

    // MARK: - Events

    @Test("A regional event names the airports it actually reaches")
    func eventsArePlaced() async throws {
        let (session, _, catalog) = try await flyingWorld(seed: 5156)
        // Long enough for the world to generate something.
        await session.advance(ticks: Fixtures.ticksPerDay * 240)
        let state = await session.snapshot
        let model = state.mapModel(catalog: catalog)
        #expect(model.events.count == state.world.activeEvents.count)
        for event in model.events {
            switch event.kind {
            case .fuelShock:
                #expect(event.isGlobal)
                #expect(event.affectedAirports.isEmpty)
            case .storm(let region), .tourismBoom(let region):
                #expect(!event.isGlobal)
                #expect(!event.affectedAirports.isEmpty)
                for code in event.affectedAirports {
                    #expect(catalog.airport(code)?.region == region)
                }
            case .airportClosure(let code):
                #expect(event.affectedAirports == [code])
            case .strike:
                #expect(!event.isGlobal)
            }
            // Whatever it touches, the routes it names must be the player's.
            for id in event.affectedPlayerRoutes {
                #expect(state.routes[id]?.airline == state.playerAirline?.id)
            }
        }
    }

    // MARK: - Opportunities

    /// The empty-map problem: a player with no routes must still be shown
    /// something worth looking at.
    @Test("A brand-new airline is offered real markets from home")
    func newAirlineHasOpportunities() async throws {
        let (session, player, catalog) = try await world()
        let state = await session.snapshot
        let model = state.mapModel(catalog: catalog)
        // The player's network is what "brand-new" means here; whether the
        // rivals have flown yet is a different question.
        #expect(state.routes(of: player).isEmpty)
        #expect(!model.opportunities.isEmpty)
        let home = try #require(model.playerHome)
        for opportunity in model.opportunities {
            #expect(opportunity.origin == home)
            #expect(opportunity.expectedDailyPassengers > 0)
            #expect(opportunity.distanceKm > 0)
        }
    }

    @Test("Opportunities never propose a market already flown")
    func opportunitiesExcludeTheNetwork() async throws {
        let (session, player, catalog) = try await flyingWorld(seed: 5157)
        let state = await session.snapshot
        let flown = Set(state.routes(of: player).map(\.market))
        for opportunity in state.marketOpportunities(catalog: catalog, limit: 12) {
            #expect(!flown.contains(Route.market(opportunity.origin,
                                                 opportunity.destination)))
        }
    }

    @Test("Opportunities open from anywhere the airline already reaches")
    func opportunitiesUseTheWholeNetwork() async throws {
        let (session, player, catalog) = try await flyingWorld(seed: 5158)
        let state = await session.snapshot
        var reachable = Set<AirportCode>()
        if let home = state.airlines[player]?.homeAirport { reachable.insert(home) }
        for route in state.routes(of: player) {
            reachable.insert(route.origin)
            reachable.insert(route.destination)
        }
        let opportunities = state.marketOpportunities(catalog: catalog, limit: 20)
        #expect(!opportunities.isEmpty)
        for opportunity in opportunities {
            #expect(reachable.contains(opportunity.origin))
        }
    }

    /// Two rankings of "where should I fly" that can disagree is one too many.
    @Test("The onboarding card and the map rank the same markets")
    func onboardingAgreesWithTheMap() async throws {
        let (session, _, catalog) = try await world(seed: 5159)
        let state = await session.snapshot
        let onboarding = try #require(state.onboardingModel(catalog: catalog,
                                                            suggestionLimit: 2))
        let markets = state.marketOpportunities(catalog: catalog, limit: 2)
        #expect(onboarding.suggestions.count == markets.count)
        for (suggestion, market) in zip(onboarding.suggestions, markets) {
            #expect(suggestion.origin == market.origin)
            #expect(suggestion.destination == market.destination)
            #expect(suggestion.expectedDailyPassengers == market.expectedDailyPassengers)
        }
    }

    @Test("The ranking is deterministic for a seed")
    func rankingIsDeterministic() async throws {
        func rank(_ seed: UInt64) async throws -> [String] {
            let (session, _, catalog) = try await world(seed: seed)
            return await session.snapshot
                .marketOpportunities(catalog: catalog, limit: 8)
                .map { "\($0.origin.raw)-\($0.destination.raw)" }
        }
        #expect(try await rank(4242) == (try await rank(4242)))
    }

    // MARK: - Cost

    /// The map model is rebuilt every simulation tick. It must stay linear in
    /// the world, not quadratic — `docs/UI_ARCHITECTURE.md` §5.
    @Test("Building the model stays cheap on a large network")
    func modelBuildIsLinear() async throws {
        let (session, player, catalog) = try await world(seed: 5160, competitors: 6)
        for _ in 0..<12 {
            _ = await session.submit(BuyUsedAircraftCommand(
                buyer: player, type: "MR220", ageYears: 4))
        }
        var state = await session.snapshot
        let fleet = state.fleet(of: player).map(\.id)
        for (index, market) in state.marketOpportunities(catalog: catalog,
                                                         limit: fleet.count).enumerated() {
            _ = await session.submit(OpenRouteCommand(
                airline: player, origin: market.origin,
                destination: market.destination, dailyRoundTrips: 3,
                ticketPrice: market.referenceFare))
            state = await session.snapshot
            if let route = state.routes(of: player).last, index < fleet.count {
                _ = await session.submit(AssignAircraftToRouteCommand(
                    airline: player, route: route.id, aircraftID: fleet[index]))
            }
        }
        await session.advance(ticks: Fixtures.ticksPerDay * 30)
        state = await session.snapshot

        // The assertion is correctness under load rather than a wall-clock
        // number, which a shared CI runner cannot promise: every airport,
        // every route and every live flight is present and well-formed.
        let model = state.mapModel(catalog: catalog)
        #expect(model.airports.count == catalog.orderedAirportCodes.count)
        #expect(model.routes.count == state.routes.count)
        #expect(model.routes.allSatisfy { $0.arc.count == 25 })
        #expect(model.flights.allSatisfy { $0.progress >= 0 && $0.progress <= 1 })
    }

    private func strikeEvent(id: Int64, by airline: AirlineID,
                             at now: SimTime) -> WorldEvent {
        var event = WorldEvent(
            id: id, kind: .strike(airline: airline), beginsAt: now,
            endsAt: SimTime(rawMinutes: now.rawMinutes
                            + GameCalendar.minutesPerDay * 3),
            severity: 0.8)
        event.hasStarted = true
        return event
    }

    /// BUG-022. A strike grounds the airline that is striking. Sharing a hub
    /// with a struck rival is normal at any large airport, so counting the
    /// player's routes through those airports made the disruption overlay
    /// report a problem the player does not have.
    @Test("A rival's strike does not disrupt the player's routes")
    func rivalStrikeLeavesThePlayerAlone() async throws {
        let (session, player, catalog) = try await flyingWorld()
        var state = await session.snapshot
        let rival = try #require(state.airlines.values.first { $0.kind == .ai })

        // The two carriers must actually meet, or the test proves nothing: the
        // shared airport is what used to manufacture the claim. Competitors
        // get aircraft at setup but open routes on their first decision day,
        // so the meeting is seeded rather than waited for.
        let playerRoute = try #require(state.routes(of: player).first)
        let hub = playerRoute.origin
        let rivalRoute = Route(
            id: RouteID(raw: 90_001), airline: rival.id, origin: hub,
            destination: rival.homeAirport,
            distanceKm: catalog.distanceKm(hub, rival.homeAirport) ?? 500,
            dailyRoundTrips: 2, ticketPrice: Money.dollars(200))
        state.routes[rivalRoute.id] = rivalRoute
        #expect(state.routes(of: rival.id).contains { $0.servesAirport(hub) })

        state.world.activeEvents = [
            strikeEvent(id: 9_001, by: rival.id, at: state.clock.now)
        ]
        let rivalStrike = try #require(state.mapModel(catalog: catalog).events.first)
        #expect(rivalStrike.affectedPlayerRoutes.isEmpty)
        // The airports are still named — the strike is real, it is just not
        // the player's.
        #expect(!rivalStrike.affectedAirports.isEmpty)

        // The player's own strike still reaches the player's routes, so the
        // fix is a distinction and not a blanket silence.
        state.world.activeEvents = [
            strikeEvent(id: 9_002, by: player, at: state.clock.now)
        ]
        let ownStrike = try #require(state.mapModel(catalog: catalog).events.first)
        #expect(!ownStrike.affectedPlayerRoutes.isEmpty)
    }

    /// BUG-023. `heading(from:to:)` has no direction to report for two
    /// identical coordinates and returns 0, so an aircraft whose progress had
    /// been clamped to 1 snapped to due north and stayed there.
    @Test("A flight at the end of its arc still points along the route")
    func headingSurvivesArrival() async throws {
        let (_, _, catalog) = try await world()
        let from = try #require(catalog.airport("ARN")).coordinate
        let to = try #require(catalog.orderedAirportCodes
            .compactMap { catalog.airport($0) }
            .first { $0.coordinate.longitude != from.longitude }).coordinate

        let midway = MapMath.heading(alongRouteFrom: from, to: to, at: 0.5)
        let arrival = MapMath.heading(alongRouteFrom: from, to: to, at: 1)
        // Not the "no direction" answer, and still recognisably the same
        // course as the leg before it.
        #expect(abs(arrival - midway) < 25)

        // Sabotage: the old expression is what the assertion above rules out.
        let ahead = MapMath.greatCirclePoint(from: from, to: to,
                                             fraction: min(1, 1 + 0.02))
        let end = MapMath.greatCirclePoint(from: from, to: to, fraction: 1)
        #expect(MapMath.heading(from: end, to: ahead) == 0)
    }

    /// The pair loops ask for incumbent counts once per candidate market, so
    /// the counts are built in one pass. That pass must agree with the scan it
    /// replaced.
    @Test("Pre-computed carrier counts agree with the per-market scan")
    func carrierCountsAgreeWithTheScan() async throws {
        let (session, _, catalog) = try await flyingWorld()
        let state = await session.snapshot
        let counts = state.carrierCountByMarket()

        // Every market that is actually flown, so the agreement is checked
        // where it matters rather than only on empty pairs.
        var served = 0
        for route in state.orderedRouteIDs.compactMap({ state.routes[$0] }) {
            let scanned = state.airlinesServing(route.origin, route.destination)
            #expect(counts[route.market] ?? 0 == scanned)
            #expect(scanned > 0)
            served += 1
        }
        #expect(served > 0, "the world must fly something")

        // And a handful of unserved pairs, where the answer must be zero on
        // both sides rather than absent on one.
        let codes = catalog.orderedAirportCodes
        for origin in codes.prefix(8) {
            for destination in codes.suffix(8) where destination != origin {
                #expect(counts[Route.market(origin, destination)] ?? 0
                        == state.airlinesServing(origin, destination))
            }
        }
    }
}

/// The antimeridian (BUG-012).
///
/// A great circle from Tokyo to Los Angeles crosses 180°. In equirectangular
/// map space its x values jump from ~0.99 to ~0.01 between two waypoints, and
/// a renderer that draws the raw polyline puts a straight line back across the
/// whole map — a route connecting nothing to nothing. These assert the
/// unwrapping that fixes it, because it is the kind of geometry bug that is
/// invisible until somebody flies the Pacific.
@Suite("Antimeridian handling")
struct AntimeridianTests {

    private func arc(_ a: (Double, Double), _ b: (Double, Double)) -> [MapPoint] {
        MapMath.arc(from: Coordinate(latitude: a.0, longitude: a.1),
                    to: Coordinate(latitude: b.0, longitude: b.1))
    }

    /// The defect itself: without unwrapping, the raw arc contains a jump.
    @Test("A Pacific crossing does contain a wrap in raw map space")
    func rawArcWraps() {
        let pacific = arc((35.6, 139.8), (33.9, -118.4))   // Tokyo → Los Angeles
        let jumps = zip(pacific, pacific.dropFirst()).filter { abs($1.x - $0.x) > 0.5 }
        #expect(!jumps.isEmpty, "the fixture must actually cross the date line")
    }

    @Test("Unwrapping removes every jump")
    func unwrappedArcIsContinuous() {
        for pair in [((35.6, 139.8), (33.9, -118.4)),      // Tokyo → LA
                     ((-36.8, 174.8), (-33.4, -70.7)),     // Auckland → Santiago
                     ((64.8, -147.7), (55.0, 82.9))] {     // Fairbanks → Novosibirsk
            let unwrapped = MapMath.unwrap(arc(pair.0, pair.1))
            for (a, b) in zip(unwrapped, unwrapped.dropFirst()) {
                #expect(abs(b.x - a.x) < 0.5,
                        "unwrapped arcs must never jump half a world")
            }
        }
    }

    /// Unwrapping must move points by whole worlds only — a shifted arc is
    /// still the same arc, or the route would no longer join its airports.
    @Test("Unwrapping shifts by whole worlds and preserves latitude")
    func unwrappingPreservesGeometry() {
        let raw = arc((35.6, 139.8), (33.9, -118.4))
        let unwrapped = MapMath.unwrap(raw)
        #expect(unwrapped.count == raw.count)
        for (original, moved) in zip(raw, unwrapped) {
            #expect(moved.y == original.y)
            let shift = moved.x - original.x
            #expect(abs(shift - shift.rounded()) < 1e-9,
                    "a point may only move by a whole world")
        }
    }

    @Test("An arc that does not cross the date line is left alone")
    func ordinaryArcIsUntouched() {
        let raw = arc((59.7, 17.9), (41.9, 12.4))          // Stockholm → Rome
        let unwrapped = MapMath.unwrap(raw)
        #expect(unwrapped == raw)
        #expect(MapMath.worldOffsets(for: unwrapped) == [0])
    }

    /// A crossing arc has to be drawn in two world copies, or one leg of it is
    /// simply missing from the screen.
    @Test("A crossing arc asks for a second world copy")
    func crossingNeedsTwoCopies() {
        let unwrapped = MapMath.unwrap(arc((35.6, 139.8), (33.9, -118.4)))
        let offsets = MapMath.worldOffsets(for: unwrapped)
        #expect(offsets.count == 2)
        #expect(offsets.contains(0))
    }

    @Test("Degenerate input does not trap")
    func degenerateInput() {
        #expect(MapMath.unwrap([]).isEmpty)
        let single = [MapPoint(x: 0.5, y: 0.5)]
        #expect(MapMath.unwrap(single) == single)
        #expect(MapMath.worldOffsets(for: []) == [0])
    }

    /// Every route in a real game must survive unwrapping with its endpoints
    /// still on its airports.
    @Test("Unwrapping keeps every real route joined to its airports")
    func realRoutesStayJoined() async throws {
        let catalog = try ContentCatalog.loadBundled()
        // Every ordered pair of airports, which is far more crossings than any
        // one save will contain.
        let codes = catalog.orderedAirportCodes
        for origin in codes.prefix(12) {
            for destination in codes.suffix(12) where destination != origin {
                guard let a = catalog.airport(origin), let b = catalog.airport(destination)
                else { continue }
                let raw = MapMath.arc(from: a.coordinate, to: b.coordinate)
                let unwrapped = MapMath.unwrap(raw)
                let first = try #require(unwrapped.first)
                let last = try #require(unwrapped.last)
                // The first point never moves, and the last is the true
                // endpoint to within a whole number of worlds.
                #expect(first == raw[0])
                let endShift = last.x - (raw.last?.x ?? 0)
                #expect(abs(endShift - endShift.rounded()) < 1e-9)
                #expect(last.y == raw.last?.y)
            }
        }
    }
}

/// Geometry the map draws with rather than reasons about (audit app-map):
/// the on-screen heading of an aircraft, which world copies a line is drawn
/// in, the camera's wrapping world, and the sun's draw clock.
@Suite("Map drawing geometry")
struct MapDrawingGeometryTests {
    private let arlanda = Coordinate(latitude: 59.65, longitude: 17.92)
    private let kennedy = Coordinate(latitude: 40.64, longitude: -73.78)

    /// MAP-03. A silhouette rotated by its true course cuts across its own
    /// line at high latitude; the drawn heading follows the projected line.
    @Test("The drawn heading follows the projected segment, not the true course")
    func drawnHeadingFollowsTheLine() {
        let fraction = 0.3
        let heading = MapMath.drawnHeading(alongRouteFrom: arlanda, to: kennedy,
                                           at: fraction)
        // The projected segment a moment either side, on a 2:1 world.
        let before = MapPoint(coordinate: MapMath.greatCirclePoint(
            from: arlanda, to: kennedy, fraction: fraction - 0.01))
        let after = MapPoint(coordinate: MapMath.greatCirclePoint(
            from: arlanda, to: kennedy, fraction: fraction + 0.01))
        let worldWidth = 1000.0, worldHeight = worldWidth / 2
        let dx = (after.x - before.x) * worldWidth
        let dy = (after.y - before.y) * worldHeight
        var screen = atan2(dx, -dy) * 180 / .pi
        if screen < 0 { screen += 360 }
        #expect(abs(heading - screen) < 1, "drawn \(heading)°, line \(screen)°")
        // And it is genuinely different from the true course where the
        // course is diagonal at high latitude: leaving Arlanda, about 290°
        // true is drawn at about 280°.
        let leaving = 0.05
        let course = MapMath.heading(alongRouteFrom: arlanda, to: kennedy, at: leaving)
        let drawn = MapMath.drawnHeading(alongRouteFrom: arlanda, to: kennedy, at: leaving)
        #expect(abs(course - drawn) > 8, "course \(course)°, drawn \(drawn)°")
    }

    @Test("Drawn heading: cardinal directions, the 60°N stretch, and the seam")
    func drawnHeadingBasics() {
        let middle = MapPoint(x: 0.5, y: 0.5)
        #expect(abs(MapMath.drawnHeading(from: middle, to: MapPoint(x: 0.5, y: 0.4)) - 0) < 1e-9)
        #expect(abs(MapMath.drawnHeading(from: middle, to: MapPoint(x: 0.6, y: 0.5)) - 90) < 1e-9)
        #expect(abs(MapMath.drawnHeading(from: middle, to: MapPoint(x: 0.5, y: 0.6)) - 180) < 1e-9)
        #expect(abs(MapMath.drawnHeading(from: middle, to: MapPoint(x: 0.4, y: 0.5)) - 270) < 1e-9)
        // A 45° course at 60°N is drawn at atan(1/cos 60°) ≈ 63.4°.
        let start = Coordinate(latitude: 60, longitude: 0)
        let course = 45.0 * .pi / 180, step = 0.01
        let end = Coordinate(latitude: 60 + step * cos(course),
                             longitude: step * sin(course) / cos(60 * Double.pi / 180))
        let drawn = MapMath.drawnHeading(from: MapPoint(coordinate: start),
                                         to: MapPoint(coordinate: end))
        #expect(abs(drawn - 63.43) < 0.1)
        // East across the dateline is east, not a turn back over the world.
        let seam = MapMath.drawnHeading(from: MapPoint(x: 0.999, y: 0.3),
                                        to: MapPoint(x: 0.001, y: 0.3))
        #expect(abs(seam - 90) < 1e-6)
    }

    /// MAP-13. Demand arcs now draw through the same copy rule as routes.
    @Test("A line is drawn in every visible world copy, plus its seam copies")
    func copiesCoverEveryVisibleWorld() {
        let ordinary = [MapPoint(x: 0.4, y: 0.3), MapPoint(x: 0.5, y: 0.3)]
        #expect(MapMath.copies(of: ordinary, visible: [0]) == [0])
        #expect(MapMath.copies(of: ordinary, visible: [-1, 0, 1]) == [-1, 0, 1])
        let crossing = MapMath.unwrap([MapPoint(x: 0.95, y: 0.3), MapPoint(x: 0.05, y: 0.3)])
        let copies = MapMath.copies(of: crossing, visible: [0, 1])
        #expect(Set(copies) == [-1, 0, 1])
        #expect(copies.count == 3, "no copy is listed twice")
    }

    /// MAP-04. The camera's x wraps instead of stopping at the dateline.
    @Test("x wraps into one world, and the nearest copy is the short way round")
    func wrapAndNearestCopy() {
        #expect(abs(MapMath.wrapX(1.08) - 0.08) < 1e-12)
        #expect(abs(MapMath.wrapX(-0.02) - 0.98) < 1e-12)
        #expect(MapMath.wrapX(0.5) == 0.5)
        #expect(MapMath.wrapX(1) == 0)
        #expect(MapMath.wrapX(-1e-18) < 1)
        #expect(abs(MapMath.nearestCopy(of: 0.02, to: 0.97) - 1.02) < 1e-12)
        #expect(abs(MapMath.nearestCopy(of: 0.97, to: 0.02) - -0.03) < 1e-12)
        #expect(MapMath.nearestCopy(of: 0.4, to: 0.6) == 0.4)
    }

    /// MAP-04. A Pacific network frames as the Pacific, not as the world.
    @Test("A network across the dateline frames the short way round")
    func pacificNetworkFramesTight() throws {
        let tokyo = MapPoint(coordinate: Coordinate(latitude: 35.76, longitude: 140.39)).x
        let honolulu = MapPoint(coordinate: Coordinate(latitude: 21.32, longitude: -157.92)).x
        let losAngeles = MapPoint(coordinate: Coordinate(latitude: 33.94, longitude: -118.41)).x
        let span = try #require(MapMath.framingSpan(ofX: [tokyo, honolulu, losAngeles]))
        #expect(abs(span.min - tokyo) < 1e-12)
        #expect(abs(span.max - (losAngeles + 1)) < 1e-12)
        #expect(span.max - span.min < 0.3)
    }

    @Test("Networks that do not cluster across the dateline keep their plain extent")
    func ordinaryNetworksAreUnchanged() throws {
        // Europe.
        let europe = try #require(MapMath.framingSpan(ofX: [0.49, 0.71, 0.52]))
        #expect(europe.min == 0.49 && europe.max == 0.71)
        // Spread round the world: wrapping would still need more than half a
        // world, so the familiar frame wins.
        let global = try #require(MapMath.framingSpan(ofX: [0.03, 0.96, 0.5]))
        #expect(global.min == 0.03 && global.max == 0.96)
        let single = try #require(MapMath.framingSpan(ofX: [0.55]))
        #expect(single.min == 0.55 && single.max == 0.55)
        #expect(MapMath.framingSpan(ofX: []) == nil)
    }

    /// MAP-09. The shade and the lights must step on the same clock.
    @Test("The sun's draw clock steps every tick, not every hour")
    func drawKeyStepsPerTick() {
        func at(_ hour: Int, _ minute: Int) -> GameDate {
            GameDate(year: 2030, month: 9, day: 6, hour: hour, minute: minute,
                     weekday: .monday, season: .autumn)
        }
        #expect(SolarGeometry.drawKey(at(18, 0)) != SolarGeometry.drawKey(at(18, 15)))
        #expect(SolarGeometry.drawKey(at(18, 30)) != SolarGeometry.drawKey(at(18, 45)))
        #expect(SolarGeometry.drawKey(at(18, 45)) == SolarGeometry.drawKey(at(18, 59)))
        #expect(SolarGeometry.drawKey(at(18, 59)) < SolarGeometry.drawKey(at(19, 0)))
    }

    /// MAP-09. At hh:45, a city the lights call dark is on the night side of
    /// the terminator built for the same date — and the hour-old terminator
    /// the cache used to hold can disagree.
    @Test("A lit city sits on the night side of the same tick's terminator")
    func litCitiesAreOnTheNightSide() {
        let quarterTo = GameDate(year: 2030, month: 9, day: 6, hour: 18, minute: 45,
                                 weekday: .monday, season: .autumn)
        var onTheHour = quarterTo
        onTheHour.minute = 0
        var disagreements = 0
        for lonStep in 0..<72 {
            for lat in stride(from: -60.0, through: 60.0, by: 5) {
                let place = Coordinate(latitude: lat, longitude: -180 + Double(lonStep) * 5)
                guard SolarGeometry.darkness(at: place, date: quarterTo) > 0.08 else { continue }
                #expect(SolarGeometry.isNightSide(place, date: quarterTo),
                        "lit at \(lat), \(place.longitude) but drawn in daylight")
                if !SolarGeometry.isNightSide(place, date: onTheHour) { disagreements += 1 }
            }
        }
        #expect(disagreements > 0, "the fixture must show the hour-old shade disagreeing")
    }
}
