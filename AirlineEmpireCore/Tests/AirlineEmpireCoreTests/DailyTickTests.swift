import Testing
@testable import AirlineEmpireCore

/// "In N days" for anything a daily system releases (MGMT-09/10). The helper
/// must count the same day boundaries `FleetSystem` acts on, or the briefing
/// says "today" for a delivery that lands tomorrow night.
@Suite("Days until a daily tick")
struct DailyTickTests {
    private let day = GameCalendar.minutesPerDay

    private func at(day d: Int64, hour: Int64 = 0, minute: Int64 = 0) -> SimTime {
        SimTime(rawMinutes: d * day + hour * 60 + minute)
    }

    @Test("A target at midnight is released that day; any later time, the next")
    func releaseDay() {
        #expect(at(day: 5).dailyTickDayIndex == 5)
        #expect(at(day: 5, minute: 1).dailyTickDayIndex == 6)
        #expect(at(day: 5, hour: 23, minute: 59).dailyTickDayIndex == 6)
    }

    /// The audit's case: due 14:00 tomorrow, viewed at 15:00 today. The old
    /// floor division said "today"; the tick that releases it is the midnight
    /// after tomorrow.
    @Test("Due tomorrow afternoon, seen this afternoon, is two boundaries away")
    func auditCase() {
        let now = at(day: 10, hour: 15)
        #expect(now.daysUntilDailyTick(of: at(day: 11, hour: 14)) == 2)
        // Due later today: released at the coming midnight.
        #expect(now.daysUntilDailyTick(of: at(day: 10, hour: 20)) == 1)
        // Already past, still waiting for its tick: the coming midnight.
        #expect(now.daysUntilDailyTick(of: at(day: 10, hour: 9)) == 1)
        // Due exactly at the coming midnight.
        #expect(now.daysUntilDailyTick(of: at(day: 11)) == 1)
    }

    @Test("Never negative")
    func neverNegative() {
        #expect(at(day: 10, hour: 3).daysUntilDailyTick(of: at(day: 2)) == 0)
    }

    /// The anchor: the engine delivers an ordered aircraft on exactly the day
    /// the helper names.
    @Test("FleetSystem delivers on the day the helper predicts")
    func agreesWithFleetSystem() async throws {
        let catalog = try ContentCatalog.loadBundled()
        let session = GameSession(state: Fixtures.newState(),
                                  systems: GamePipeline.standard(),
                                  catalog: catalog)
        _ = await session.submit(FoundAirlineCommand(
            airlineName: "Tick Air", kind: .player, homeAirport: "ARN",
            startingCash: Money.dollars(200_000_000)))
        let player = try #require(await session.snapshot.playerAirline).id
        _ = await session.submit(BuyUsedAircraftCommand(
            buyer: player, type: "MR180", ageYears: 6))

        var state = await session.snapshot
        let aircraftID = try #require(state.fleet(of: player).first).id
        let now = state.clock.now
        // Tomorrow at 14:00, by test surgery.
        let target = SimTime(rawMinutes: (now.dayIndex + 1) * day + 14 * 60)
        state.aircraft[aircraftID]?.status = .ordered(deliveryAt: target)
        let predicted = now.daysUntilDailyTick(of: target)
        #expect(predicted == 2)

        let replay = GameSession(state: state, systems: GamePipeline.standard(),
                                 catalog: catalog)
        var deliveredOn: Int64?
        for _ in 0..<(Fixtures.ticksPerDay * 4) {
            await replay.advance(ticks: 1)
            let snap = await replay.snapshot
            if case .ordered = snap.aircraft[aircraftID]?.status {} else {
                deliveredOn = snap.clock.now.dayIndex
                break
            }
        }
        #expect(deliveredOn == now.dayIndex + Int64(predicted))
    }
}

/// MGMT-22: the airport screen's "open a route from home" offer.
@Suite("Route suggestion for a chosen pair")
struct RouteSuggestionFactoryTests {
    @Test("A real pair gets real demand, and agrees with the route sheet's list")
    func realPairHasDemand() async throws {
        let catalog = try ContentCatalog.loadBundled()
        let session = GameSession(state: Fixtures.newState(),
                                  systems: GamePipeline.standard(),
                                  catalog: catalog)
        _ = await session.submit(FoundAirlineCommand(
            airlineName: "Pair Air", kind: .player, homeAirport: "ARN",
            startingCash: Money.dollars(200_000_000)))
        let state = await session.snapshot
        let home: AirportCode = "ARN"
        let candidate = try #require(state.marketCandidates(from: home, catalog: catalog).first)
        let suggestion = try #require(
            state.routeSuggestion(from: home, to: candidate.destination, catalog: catalog))
        #expect(suggestion.expectedDailyPassengers > 0)
        #expect(suggestion.expectedDailyPassengers == candidate.expectedDailyPassengers)
        #expect(suggestion.referenceFare == candidate.referenceFare)
        #expect(suggestion.distanceKm == candidate.distanceKm)
        #expect(state.routeSuggestion(from: home, to: home, catalog: catalog) == nil)
    }
}
