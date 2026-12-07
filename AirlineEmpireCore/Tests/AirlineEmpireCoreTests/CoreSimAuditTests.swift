import Foundation
import Testing
@testable import AirlineEmpireCore

/// Regression tests for the core-simulation audit (CORESIM-01…13), MGMT-02
/// and the data half of RIV-02. Each test reproduces the audit's scenario
/// and pins the fixed behaviour.

/// Takes the player's balance to `leave` on day `day`, once: the shortest
/// route into administration.
private struct DebitOnce: SimulationSystem {
    let id = "test.debitOnce"
    let cadence = Cadence.daily
    let day: Int64
    let leave: Money
    func update(state: inout GameState, context: SimContext) {
        guard state.clock.now.dayIndex == day, let player = state.playerAirline else { return }
        let balance = state.ledger.balance(of: player.id)
        state.ledger.post(airline: player.id, category: .overhead,
                          amount: -(balance - leave), at: context.current)
    }
}

/// Starts a 60-day European tourism boom on day 5.
private struct InjectEuropeBoom: SimulationSystem {
    let id = "test.injectBoom"
    let cadence = Cadence.daily
    func update(state: inout GameState, context: SimContext) {
        guard state.clock.now.dayIndex == 5 else { return }
        var event = WorldEvent(id: 9_999, kind: .tourismBoom(region: .europe),
                               beginsAt: context.current,
                               endsAt: context.current + .days(60), severity: 0.35)
        event.hasStarted = true
        state.world.activeEvents.append(event)
    }
}

private func engine(from state: GameState, catalog: ContentCatalog,
                    systems: [any SimulationSystem] = []) -> SimulationEngine {
    SimulationEngine(state: state, systems: systems, catalog: catalog)
}

@Suite("Core sim audit: routes and scheduling")
struct CoreSimRouteAuditTests {

    /// CORESIM-01: a turboprop at ARN was accepted onto MAD–BCN, which it
    /// can fly but never reach, and sat billing for good.
    @Test func assignRejectsAircraftThatCannotFerryToTheRoute() throws {
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine()
        #expect(engine.applyNow(LeaseAircraftCommand(lessee: airline, type: "NA70",
                                                     termMonths: 12)) == .applied)
        let aircraft = try #require(engine.state.fleet(of: airline).first)
        #expect(engine.applyNow(OpenRouteCommand(airline: airline, origin: "MAD",
                                                 destination: "BCN", dailyRoundTrips: 2,
                                                 ticketPrice: .dollars(90))) == .applied)
        let route = try #require(engine.state.routes(of: airline).first)
        let spec = try #require(catalog.aircraftType("NA70"))
        #expect(route.distanceKm <= spec.rangeKm, "precondition: the route itself is in range")

        let command = AssignAircraftToRouteCommand(airline: airline, route: route.id,
                                                   aircraftID: aircraft.id)
        #expect(command.validate(state: engine.state, catalog: catalog)?.code
                == "route.unreachableFromLocation")
        #expect(FlightSchedulingSystem.ferryTarget(for: aircraft, route: route,
                                                   catalog: catalog) == nil)

        // The picker says so too, naming where it is parked.
        let candidate = engine.state.candidate(aircraft: aircraft, route: route, catalog: catalog)
        guard case .parkedOutOfReach(let at, let nearerEndKm, let rangeKm)? = candidate.blocker else {
            Issue.record("expected a blocker, got \(String(describing: candidate.blocker))")
            return
        }
        #expect(at == "ARN")
        #expect(rangeKm == spec.rangeKm)
        #expect(nearerEndKm > spec.rangeKm)
        #expect(nearerEndKm == min(catalog.distanceKm("ARN", "MAD")!,
                                   catalog.distanceKm("ARN", "BCN")!))
    }

    /// The same aircraft onto a route it can ferry to is still accepted.
    @Test func reachableRouteAwayFromTheAircraftIsStillAccepted() throws {
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine()
        #expect(engine.applyNow(LeaseAircraftCommand(lessee: airline, type: "NA70",
                                                     termMonths: 12)) == .applied)
        let aircraft = try #require(engine.state.fleet(of: airline).first)
        #expect(engine.applyNow(OpenRouteCommand(airline: airline, origin: "CPH",
                                                 destination: "HAM", dailyRoundTrips: 2,
                                                 ticketPrice: .dollars(90))) == .applied)
        let route = try #require(engine.state.routes(of: airline).first)
        #expect(FlightSchedulingSystem.ferryTarget(for: aircraft, route: route,
                                                   catalog: catalog)?.airport == "CPH")
        #expect(engine.applyNow(AssignAircraftToRouteCommand(
            airline: airline, route: route.id, aircraftID: aircraft.id)) == .applied)
    }

    /// CORESIM-03: a turboprop and a jet on one route each fly their own
    /// block time, and the route's capacity is the sum of their rotations.
    @Test func mixedFleetEachAirframeFliesItsOwnBlockTime() throws {
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine()
        #expect(engine.applyNow(LeaseAircraftCommand(lessee: airline, type: "NA70",
                                                     termMonths: 12)) == .applied)
        #expect(engine.applyNow(LeaseAircraftCommand(lessee: airline, type: "MR180",
                                                     termMonths: 12)) == .applied)
        #expect(engine.applyNow(OpenRouteCommand(airline: airline, origin: "ARN",
                                                 destination: "CPH", dailyRoundTrips: 8,
                                                 ticketPrice: .dollars(90))) == .applied)
        let routeID = try #require(engine.state.routes(of: airline).first).id
        for aircraft in engine.state.fleet(of: airline) {
            #expect(engine.applyNow(AssignAircraftToRouteCommand(
                airline: airline, route: routeID, aircraftID: aircraft.id)) == .applied)
        }
        engine.advance(ticks: Fixtures.ticksPerDay + 1)
        let state = engine.state
        let route = try #require(state.routes[routeID])
        let ops = catalog.tuning.ops

        var typesFlown = Set<AircraftTypeCode>()
        for flight in state.flights.values where flight.kind == .revenue {
            let aircraft = try #require(state.aircraft[flight.aircraft])
            let spec = try #require(catalog.aircraftType(aircraft.typeCode))
            typesFlown.insert(aircraft.typeCode)
            #expect(flight.flightMinutes == FlightSchedulingSystem.flightMinutes(
                distanceKm: route.distanceKm, cruiseSpeedKmh: spec.cruiseSpeedKmh,
                overheadMinutes: ops.flightOverheadMinutes))
        }
        #expect(typesFlown == ["NA70", "MR180"])

        let perType = try ["NA70", "MR180"].map { code -> Int in
            let spec = try #require(catalog.aircraftType(AircraftTypeCode(code)))
            return FlightSchedulingSystem.roundTripsPerDay(spec: spec, on: route,
                                                           state: state, catalog: catalog)
        }
        #expect(FlightSchedulingSystem.rotationCapacity(route: route, state: state,
                                                        catalog: catalog)
                == perType.reduce(0, +))
    }

    /// CORESIM-13: route commands refuse an airline that has collapsed.
    @Test func routeCommandsRejectCollapsedAirline() throws {
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine()
        #expect(engine.applyNow(LeaseAircraftCommand(lessee: airline, type: "MR180",
                                                     termMonths: 12)) == .applied)
        #expect(engine.applyNow(OpenRouteCommand(airline: airline, origin: "ARN",
                                                 destination: "CPH", dailyRoundTrips: 2,
                                                 ticketPrice: .dollars(90))) == .applied)
        var state = engine.state
        state.airlines[airline]!.status = .collapsed
        let aircraft = try #require(state.fleet(of: airline).first)
        let route = try #require(state.routes(of: airline).first)
        #expect(OpenRouteCommand(airline: airline, origin: "ARN", destination: "OSL",
                                 dailyRoundTrips: 2, ticketPrice: .dollars(90))
            .validate(state: state, catalog: catalog)?.code == "route.unknownAirline")
        #expect(AssignAircraftToRouteCommand(airline: airline, route: route.id,
                                             aircraftID: aircraft.id)
            .validate(state: state, catalog: catalog)?.code == "route.unknownAirline")
    }
}

@Suite("Core sim audit: demand and fares")
struct CoreSimDemandAuditTests {

    /// Revenue and passengers the route took on day 3, with the fare at
    /// `midnightFare` across the booking tick and `dayFare` from 01:00.
    private func dayThree(midnightFare: Money, dayFare: Money) throws
        -> (revenueCents: Int64, passengers: Int64, yield: Double, route: Route) {
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine()
        #expect(engine.applyNow(LeaseAircraftCommand(lessee: airline, type: "MR180",
                                                     termMonths: 12)) == .applied)
        let aircraft = try #require(engine.state.fleet(of: airline).first)
        #expect(engine.applyNow(OpenRouteCommand(airline: airline, origin: "ARN",
                                                 destination: "LHR", dailyRoundTrips: 2,
                                                 ticketPrice: dayFare)) == .applied)
        let routeID = try #require(engine.state.routes(of: airline).first).id
        #expect(engine.applyNow(AssignAircraftToRouteCommand(
            airline: airline, route: routeID, aircraftID: aircraft.id)) == .applied)
        engine.advance(ticks: Fixtures.ticksPerDay * 3 - 4)        // 23:00, day 2
        _ = engine.applyNow(SetRoutePriceCommand(airline: airline, route: routeID,
                                                 ticketPrice: midnightFare))
        engine.advance(ticks: 8)                                    // 01:00, day 3: booked
        _ = engine.applyNow(SetRoutePriceCommand(airline: airline, route: routeID,
                                                 ticketPrice: dayFare))
        let before = try #require(engine.state.routes[routeID]).economicsThisMonth
        engine.advance(ticks: Fixtures.ticksPerDay - 8)            // 23:00, day 3
        let route = try #require(engine.state.routes[routeID])
        let after = route.economicsThisMonth
        let spec = try #require(catalog.aircraftType("MR180"))
        let yield = aircraft.cabin(for: spec).yieldMultiplier(tuning: catalog.tuning.cabin)
        return (after.revenueCents - before.revenueCents,
                after.passengers - before.passengers, yield, route)
    }

    /// CORESIM-02: a cheap fare at midnight and an expensive one after it
    /// sold the cheap fare's volume at the expensive fare (+63% revenue).
    @Test func fareChangeAfterBookingDoesNotRepriceTodaysPassengers() throws {
        let trick = try dayThree(midnightFare: .dollars(80), dayFare: .dollars(300))
        try #require(trick.passengers > 0)
        #expect(trick.route.ticketPrice == .dollars(300))
        #expect(trick.route.fareToday == .dollars(80))
        // Every passenger pays the fare booked at, within a cent a flight.
        let expected = 8_000.0 * trick.yield * Double(trick.passengers)
        #expect(abs(Double(trick.revenueCents) - expected) <= 10)

        let honest = try dayThree(midnightFare: .dollars(300), dayFare: .dollars(300))
        #expect(trick.revenueCents < honest.revenueCents * 2,
                "the midnight trick should not out-earn an honest fare by a wide margin")
        let honestExpected = 30_000.0 * honest.yield * Double(honest.passengers)
        #expect(abs(Double(honest.revenueCents) - honestExpected) <= 10)
    }

    /// CORESIM-10: a route that has never flown is credited with the
    /// unproven operations score, not the perfect record of empty stats.
    @Test func reopenedRouteDoesNotStartWithPerfectOperations() throws {
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine()
        #expect(engine.applyNow(LeaseAircraftCommand(lessee: airline, type: "MR180",
                                                     termMonths: 12)) == .applied)
        let aircraft = try #require(engine.state.fleet(of: airline).first)
        #expect(engine.applyNow(OpenRouteCommand(airline: airline, origin: "ARN",
                                                 destination: "CPH", dailyRoundTrips: 2,
                                                 ticketPrice: .dollars(90))) == .applied)
        let routeID = try #require(engine.state.routes(of: airline).first).id
        #expect(engine.applyNow(AssignAircraftToRouteCommand(
            airline: airline, route: routeID, aircraftID: aircraft.id)) == .applied)
        let route = try #require(engine.state.routes[routeID])
        #expect(route.stats.totalFlights == 0)
        let tuning = catalog.tuning.demand
        let terms = try #require(DemandSystem.offerQualityTerms(route: route, state: engine.state,
                                                                catalog: catalog))
        #expect(terms.operations == tuning.operationsBase
                + tuning.operationsWeight * DemandSystem.unprovenOperationsScore)
        #expect(terms.operations < tuning.operationsBase + tuning.operationsWeight)
    }
}

@Suite("Core sim audit: fleet and leases")
struct CoreSimFleetAuditTests {

    private func leasePayments(_ engine: SimulationEngine, _ airline: AirlineID) -> [Transaction] {
        engine.state.ledger.recent.filter { $0.airline == airline && $0.category == .leasePayment }
    }

    /// CORESIM-04: a lease signed at 23:00 on 31 January paid a full month,
    /// then a second an hour later.
    @Test func leaseSignedOnMonthEndIsNotBilledTwice() throws {
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine()
        let spec = try #require(catalog.aircraftType("NA70"))
        engine.advance(ticks: 31 * Fixtures.ticksPerDay - 4)       // 23:00, 31 Jan
        #expect(engine.applyNow(LeaseAircraftCommand(lessee: airline, type: "NA70",
                                                     termMonths: 6)) == .applied)
        engine.advance(ticks: 8)                                    // past 1 Feb
        let payments = leasePayments(engine, airline)
        #expect(payments.count == 2)
        let signing = try #require(payments.first).amount
        // One hour of a 31-day month.
        #expect(signing == -Money(rounding: spec.leaseMonthly.asDouble * 60 / (31 * 1_440)))
        #expect(payments.last?.amount == -spec.leaseMonthly)
        let aircraft = try #require(engine.state.fleet(of: airline).first)
        guard case .leased(_, let remaining) = aircraft.ownership else {
            Issue.record("expected a lease"); return
        }
        // The stub month is not one of the six: February was the first.
        #expect(remaining == 5)
    }

    /// Signing on the boundary tick itself, before that tick's billing:
    /// the billing charges the month, and signing charges nothing more.
    @Test func leaseSignedOnTheBoundaryTickPaysTheMonthOnce() throws {
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine()
        let spec = try #require(catalog.aircraftType("NA70"))
        engine.advance(ticks: 31 * Fixtures.ticksPerDay - 1)       // 23:45, 31 Jan
        engine.enqueue(LeaseAircraftCommand(lessee: airline, type: "NA70", termMonths: 6))
        engine.advance(ticks: 1)                                    // 00:00, 1 Feb
        let payments = leasePayments(engine, airline)
        #expect(payments.map(\.amount) == [-spec.leaseMonthly])
        let aircraft = try #require(engine.state.fleet(of: airline).first)
        guard case .leased(_, let remaining) = aircraft.ownership else {
            Issue.record("expected a lease"); return
        }
        #expect(remaining == 5)
    }

    /// Signing at the start of a month between ticks still pays that month
    /// as the term's first, as it always has.
    @Test func leaseSignedAtMonthStartPaysTheFirstMonth() {
        let rate = Money.dollars(310_000)
        let start = LeaseAircraftCommand.signingCharge(monthlyRate: rate, at: SimTime(rawMinutes: 0),
                                                       startYear: 2030)
        #expect(start.charge == rate)
        #expect(start.paysFirstMonth)
        let mid = LeaseAircraftCommand.signingCharge(
            monthlyRate: rate, at: SimTime(rawMinutes: 15 * GameCalendar.minutesPerDay),
            startYear: 2030)
        #expect(mid.charge == .dollars(160_000))   // 16 of January's 31 days
        #expect(!mid.paysFirstMonth)
    }

    /// CORESIM-12: a check that falls due while the aircraft is flying waits
    /// for it to be done, rather than running its clock in the air.
    @Test func checkDoesNotStartOnAnAirborneAircraft() throws {
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine()
        #expect(engine.applyNow(LeaseAircraftCommand(lessee: airline, type: "MR180",
                                                     termMonths: 12)) == .applied)
        let aircraftID = try #require(engine.state.fleet(of: airline).first).id
        #expect(engine.applyNow(OpenRouteCommand(airline: airline, origin: "ARN",
                                                 destination: "LHR", dailyRoundTrips: 2,
                                                 ticketPrice: .dollars(160))) == .applied)
        let routeID = try #require(engine.state.routes(of: airline).first).id
        #expect(engine.applyNow(AssignAircraftToRouteCommand(
            airline: airline, route: routeID, aircraftID: aircraftID)) == .applied)
        // Fly until the aircraft is airborne.
        var steps = 0
        while steps < Fixtures.ticksPerDay * 3 {
            if let flightID = engine.state.aircraft[aircraftID]?.activeFlight,
               case .enRoute = engine.state.flights[flightID]?.phase { break }
            engine.advance(ticks: 1)
            steps += 1
        }
        var state = engine.state
        try #require(state.aircraft[aircraftID]?.activeFlight != nil)
        let fleet = catalog.tuning.fleet
        state.aircraft[aircraftID]!.condition = fleet.maintenanceConditionThreshold
        let now = state.clock.now
        let tick = SimDuration(minutes: state.meta.tickMinutes)
        FleetSystem().update(state: &state, context: SimContext(
            previous: now, current: now + tick, tick: tick, catalog: catalog,
            events: EventCollector()))
        #expect(state.aircraft[aircraftID]?.status == .active, "no check while airborne")

        // Once it is free, the next daily tick starts it.
        state.aircraft[aircraftID]!.activeFlight = nil
        FleetSystem().update(state: &state, context: SimContext(
            previous: now, current: now + tick, tick: tick, catalog: catalog,
            events: EventCollector()))
        guard case .inMaintenance? = state.aircraft[aircraftID]?.status else {
            Issue.record("expected the check to start once landed"); return
        }
    }

    /// CORESIM-13: acquisitions refuse a collapsed airline.
    @Test func fleetCommandsRejectCollapsedAirline() throws {
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine()
        var state = engine.state
        state.airlines[airline]!.status = .collapsed
        #expect(BuyNewAircraftCommand(buyer: airline, type: "NA70")
            .validate(state: state, catalog: catalog)?.code == "fleet.unknownAirline")
        #expect(BuyUsedAircraftCommand(buyer: airline, type: "NA70", ageYears: 4)
            .validate(state: state, catalog: catalog)?.code == "fleet.unknownAirline")
        #expect(LeaseAircraftCommand(lessee: airline, type: "NA70", termMonths: 12)
            .validate(state: state, catalog: catalog)?.code == "fleet.unknownAirline")
    }
}

@Suite("Core sim audit: finance and administration")
struct CoreSimFinanceAuditTests {

    /// An airline with an owned MR180 flying ARN–LHR and an idle leased NA70,
    /// driven to −$10M and through the administration grace period.
    private func administered() throws -> (SimulationEngine, AirlineID) {
        let (_, engine, airline) = try FleetFixtures.catalogAndEngine(
            systems: GamePipeline.standard() + [DebitOnce(day: 2, leave: .dollars(-10_000_000))])
        #expect(engine.applyNow(BuyUsedAircraftCommand(buyer: airline, type: "MR180",
                                                       ageYears: 3)) == .applied)
        let owned = try #require(engine.state.fleet(of: airline).first).id
        #expect(engine.applyNow(LeaseAircraftCommand(lessee: airline, type: "NA70",
                                                     termMonths: 12)) == .applied)
        #expect(engine.applyNow(OpenRouteCommand(airline: airline, origin: "ARN",
                                                 destination: "LHR", dailyRoundTrips: 2,
                                                 ticketPrice: .dollars(160))) == .applied)
        let route = try #require(engine.state.routes(of: airline).first).id
        #expect(engine.applyNow(AssignAircraftToRouteCommand(
            airline: airline, route: route, aircraftID: owned)) == .applied)
        engine.advance(ticks: Fixtures.ticksPerDay * 14)
        let state = engine.state
        try #require(state.airlines[airline]?.administrationCount == 1)
        try #require(state.airlines[airline]?.status == .active)
        return (engine, airline)
    }

    /// CORESIM-05: the feed said "entered administration" and never which
    /// aircraft went.
    @Test func administrationShedsReachThePlayerFeed() throws {
        let (engine, _) = try administered()
        let feed = engine.state.eventLog.playerFeed.map(\.kind)
        #expect(feed.contains { if case .aircraftSold = $0 { true } else { false } })
        #expect(feed.contains { if case .leaseReturned = $0 { true } else { false } })
    }

    /// CORESIM-11: a route the shedding emptied kept its slots and route
    /// payroll with nothing to fly it.
    @Test func administrationClosesRoutesItEmptied() throws {
        let (engine, airline) = try administered()
        let state = engine.state
        #expect(state.fleet(of: airline).isEmpty)
        #expect(state.routes(of: airline).isEmpty)
        #expect(state.world.slotsHeld(by: airline, at: "ARN") == 0)
        #expect(state.world.slotsHeld(by: airline, at: "LHR") == 0)
        #expect(state.world.marketMoves.contains {
            $0.airline == airline && $0.kind == .left
                && Set([$0.origin, $0.destination]) == Set<AirportCode>(["ARN", "LHR"])
        })
    }

    /// CORESIM-07: the loan the player chose is the one repaid, even after
    /// the list shifted under the index the screen drew it with.
    @Test func repayTargetsTheLoanTheUserChose() throws {
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine(systems: [])
        #expect(engine.applyNow(TakeLoanCommand(airline: airline, amount: .dollars(20_000_000),
                                                termMonths: 24)) == .applied)
        engine.advance(ticks: 1)
        #expect(engine.applyNow(TakeLoanCommand(airline: airline, amount: .dollars(5_000_000),
                                                termMonths: 24)) == .applied)
        let loans = try #require(engine.state.airlines[airline]?.loans)
        try #require(loans.count == 2)
        let chosen = loans[1]
        let command = RepayLoanCommand(airline: airline, loan: chosen, in: loans)
        #expect(command.loanIndex == 1)

        // The first loan leaves the list before the tap lands.
        var shifted = engine.state
        shifted.airlines[airline]!.loans.remove(at: 0)
        let later = SimulationEngine(state: shifted, systems: [], catalog: catalog)
        #expect(RepayLoanCommand(airline: airline, loanIndex: 1)
            .validate(state: later.state, catalog: catalog)?.code == "finance.noSuchLoan")
        #expect(RepayLoanCommand(airline: airline, loan: loans[0], in: loans)
            .validate(state: later.state, catalog: catalog)?.code == "finance.noSuchLoan")
        #expect(later.applyNow(command) == .applied)
        #expect(later.state.airlines[airline]?.loans.isEmpty == true)
        #expect(later.state.ledger.recent.last { $0.category == .loanPrincipal }?.amount
                == -chosen.principalRemaining)
    }

    /// Codex review on PR #57: two loans drawn in the same tick share
    /// `takenAt`. A stale copy of one (a monthly payment changed it while the
    /// confirmation was open) must refuse, not repay whichever sits first.
    @Test func ambiguousSameTickLoansAreNeverConfused() throws {
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine(systems: [])
        #expect(engine.applyNow(TakeLoanCommand(airline: airline, amount: .dollars(20_000_000),
                                                termMonths: 24)) == .applied)
        #expect(engine.applyNow(TakeLoanCommand(airline: airline, amount: .dollars(5_000_000),
                                                termMonths: 24)) == .applied)
        let loans = try #require(engine.state.airlines[airline]?.loans)
        try #require(loans.count == 2 && loans[0].takenAt == loans[1].takenAt)

        // A fresh copy still names its own loan.
        let fresh = RepayLoanCommand(airline: airline, loan: loans[1], in: loans)
        #expect(fresh.loanIndex == 1)

        // A stale copy of the second loan: its value no longer matches.
        var stale = loans[1]
        stale.principalRemaining = stale.principalRemaining - .dollars(100_000)
        let command = RepayLoanCommand(airline: airline, loan: stale, in: loans)
        #expect(command.validate(state: engine.state, catalog: catalog)?.code
                == "finance.noSuchLoan")

        // And an index that no longer points at a loan of that time refuses
        // rather than falling back to the first same-time loan.
        var shifted = engine.state
        shifted.airlines[airline]!.loans.remove(at: 1)
        shifted.airlines[airline]!.loans.append(loans[1])
        shifted.airlines[airline]!.loans.insert(
            Loan(principalRemaining: .dollars(1_000_000), annualRateBasisPoints: 900,
                 monthlyPayment: .dollars(50_000), monthsRemaining: 24,
                 takenAt: SimTime(rawMinutes: loans[0].takenAt.rawMinutes + 60)), at: 0)
        #expect(RepayLoanCommand(airline: airline, loanIndex: 0, loanTakenAt: loans[0].takenAt)
            .validate(state: shifted, catalog: catalog)?.code == "finance.noSuchLoan")
    }

    /// CORESIM-13: a collapsed airline repays nothing.
    @Test func repayRejectsCollapsedAirline() throws {
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine(systems: [])
        #expect(engine.applyNow(TakeLoanCommand(airline: airline, amount: .dollars(5_000_000),
                                                termMonths: 24)) == .applied)
        var state = engine.state
        state.airlines[airline]!.status = .collapsed
        #expect(RepayLoanCommand(airline: airline, loanIndex: 0)
            .validate(state: state, catalog: catalog)?.code == "finance.unknownAirline")
    }

    /// MGMT-02: "Leverage 100%" beside "Debt $0" for an overdrawn,
    /// all-leased airline.
    @Test func debtFreeAirlineWithNoAssetsHasZeroLeverage() throws {
        let (_, engine, airline) = try FleetFixtures.catalogAndEngine(systems: [])
        var state = engine.state
        state.ledger.post(airline: airline, category: .overhead,
                          amount: -(state.ledger.balance(of: airline) + .dollars(1_000_000)),
                          at: state.clock.now)
        let borrower = try #require(state.airlines[airline])
        #expect(CreditMath.assets(of: airline, state: state) == .zero)
        #expect(CreditMath.debtRatio(of: borrower, state: state) == 0)
        // Debt with nothing behind it is still fully leveraged.
        #expect(CreditMath.debtRatio(of: borrower, state: state,
                                     additional: .dollars(1_000_000)) == 1)
    }

    /// CORESIM-06 and RIV-02: route economics carry the service cost the
    /// ledger posted, and the seats the month's departures offered.
    @Test func routeDirectProfitIncludesServiceCost() throws {
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine()
        #expect(engine.applyNow(LeaseAircraftCommand(lessee: airline, type: "MR180",
                                                     termMonths: 12)) == .applied)
        let aircraft = try #require(engine.state.fleet(of: airline).first)
        #expect(engine.applyNow(OpenRouteCommand(airline: airline, origin: "ARN",
                                                 destination: "LHR", dailyRoundTrips: 2,
                                                 ticketPrice: .dollars(160))) == .applied)
        let routeID = try #require(engine.state.routes(of: airline).first).id
        #expect(engine.applyNow(AssignAircraftToRouteCommand(
            airline: airline, route: routeID, aircraftID: aircraft.id)) == .applied)
        engine.advance(ticks: Fixtures.ticksPerDay * 4)
        let state = engine.state
        let economics = try #require(state.routes[routeID]).economicsThisMonth
        let posted = state.ledger.recent
            .filter { $0.airline == airline && $0.category == .passengerService }
            .reduce(Money.zero) { $0 + $1.amount }
        try #require(posted < .zero)
        #expect(economics.serviceCents == -posted.cents)
        #expect(economics.directOperatingProfit.cents == economics.revenueCents
                - economics.fuelCents - economics.feesCents - economics.crewCents
                - economics.serviceCents)

        let spec = try #require(catalog.aircraftType("MR180"))
        let seats = Int64(aircraft.cabin(for: spec).totalSeats)
        #expect(economics.seatsFlown > 0)
        #expect(economics.seatsFlown % seats == 0)
        let loadFactor = try #require(economics.loadFactor)
        #expect(loadFactor > 0 && loadFactor <= 1)
    }
}

@Suite("Core sim audit: reputation and progression")
struct CoreSimProgressionAuditTests {

    /// CORESIM-09: only delivered aircraft on a route set the comfort target.
    @Test func parkedAircraftDoNotLiftComfort() throws {
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine()
        #expect(engine.applyNow(LeaseAircraftCommand(lessee: airline, type: "MR180",
                                                     termMonths: 12)) == .applied)
        let flying = try #require(engine.state.fleet(of: airline).first).id
        #expect(engine.applyNow(LeaseAircraftCommand(lessee: airline, type: "NA70",
                                                     termMonths: 12)) == .applied)
        #expect(engine.applyNow(BuyNewAircraftCommand(buyer: airline, type: "NA70")) == .applied)
        #expect(engine.applyNow(OpenRouteCommand(airline: airline, origin: "ARN",
                                                 destination: "CPH", dailyRoundTrips: 2,
                                                 ticketPrice: .dollars(90))) == .applied)
        let route = try #require(engine.state.routes(of: airline).first).id
        #expect(engine.applyNow(AssignAircraftToRouteCommand(
            airline: airline, route: route, aircraftID: flying)) == .applied)
        let state = engine.state
        #expect(state.fleet(of: airline).count == 3)
        let measured = ReputationSystem.comfortFleet(of: airline, state: state)
        #expect(measured.map(\.id) == [flying])
        let snapshot = try #require(FleetComfortSnapshot.make(airline: airline, state: state,
                                                              catalog: catalog))
        #expect(snapshot.aircraftCount == 1)
        #expect(snapshot.seatWeightedComfort
                == ReputationSystem.seatWeightedComfort(of: measured, catalog: catalog))
    }

    /// CORESIM-09: an order is not yet an aircraft owned, nor part of the
    /// fleet a gate counts.
    @Test func orderedAircraftDoNotPassFleetGate() throws {
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine()
        #expect(engine.applyNow(BuyNewAircraftCommand(buyer: airline, type: "NA70")) == .applied)
        let state = engine.state
        let player = try #require(state.airlines[airline])
        let tuning = catalog.tuning.progression
        let regional = EraGate.requirements(for: .regional, player: player, state: state,
                                            catalog: catalog, tuning: tuning)
        #expect(regional.first { $0.kind == .ownsAircraft }?.current == 0)
        let international = EraGate.requirements(for: .international, player: player,
                                                 state: state, catalog: catalog, tuning: tuning)
        #expect(international.first { $0.kind == .fleetSize }?.current == 0)
    }

    /// CORESIM-08: a boom rush over a four-route network offered $6.2M.
    @Test func boomRushRewardIsBounded() throws {
        var systems = GamePipeline.standard()
        systems.insert(InjectEuropeBoom(), at: 0)
        let (catalog, engine, airline) = try FleetFixtures.catalogAndEngine(
            cash: .dollars(300_000_000), systems: systems)
        let tuning = catalog.tuning.progression
        #expect(tuning.boomRushRewardCap == .dollars(1_000_000))
        let pairs: [(AirportCode, Money)] = [("LHR", .dollars(160)), ("CPH", .dollars(80)),
                                             ("OSL", .dollars(75)), ("HEL", .dollars(75))]
        for (destination, fare) in pairs {
            #expect(engine.applyNow(OpenRouteCommand(airline: airline, origin: "ARN",
                                                     destination: destination,
                                                     dailyRoundTrips: 3,
                                                     ticketPrice: fare)) == .applied)
            let route = try #require(engine.state.routes(of: airline)
                .first { $0.destination == destination }).id
            #expect(engine.applyNow(LeaseAircraftCommand(lessee: airline, type: "MR180",
                                                         termMonths: 12)) == .applied)
            let aircraft = try #require(engine.state.fleet(of: airline)
                .first { $0.assignedRoute == nil }).id
            #expect(engine.applyNow(AssignAircraftToRouteCommand(
                airline: airline, route: route, aircraftID: aircraft)) == .applied)
        }
        engine.advance(ticks: Fixtures.ticksPerDay * 6)
        let missions = engine.state.progression.missions
        try #require(!missions.isEmpty)
        for mission in missions {
            #expect(mission.reward <= tuning.boomRushRewardCap)
            #expect(mission.reward >= tuning.boomRushRewardFloor)
        }
        // This network's per-pax figure is far past the cap.
        #expect(missions.contains { $0.reward == tuning.boomRushRewardCap })
    }
}

@Suite("Core sim audit: old saves")
struct CoreSimSaveCompatibilityTests {

    /// Route economics and fares written before these fields existed decode
    /// with zeros and no booked fare.
    @Test func routeFieldsDecodeFromOlderSaves() throws {
        var route = Route(id: RouteID(raw: 7), airline: AirlineID(raw: 1), origin: "ARN",
                          destination: "CPH", distanceKm: 520, dailyRoundTrips: 2,
                          ticketPrice: .dollars(90))
        route.economicsThisMonth = RouteMonthEconomics(revenueCents: 100, fuelCents: 10,
                                                       feesCents: 5, crewCents: 3,
                                                       serviceCents: 2, passengers: 4,
                                                       seatsFlown: 8)
        route.fareToday = .dollars(80)
        let data = try JSONEncoder().encode(route)
        var tree = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        tree["fareToday"] = nil
        var month = try #require(tree["economicsThisMonth"] as? [String: Any])
        month["serviceCents"] = nil
        month["seatsFlown"] = nil
        tree["economicsThisMonth"] = month
        let old = try JSONSerialization.data(withJSONObject: tree)
        let decoded = try JSONDecoder().decode(Route.self, from: old)
        #expect(decoded.fareToday == nil)
        #expect(decoded.bookedFare == .dollars(90))
        #expect(decoded.economicsThisMonth.serviceCents == 0)
        #expect(decoded.economicsThisMonth.seatsFlown == 0)
        #expect(decoded.economicsThisMonth.loadFactor == nil)
        #expect(decoded.economicsThisMonth.revenueCents == 100)
        #expect(decoded.economicsThisMonth.passengers == 4)
        // And the new fields round-trip.
        #expect(try JSONDecoder().decode(Route.self, from: data) == route)
    }

    /// The index-only repay command logged before `loanTakenAt` decodes.
    @Test func repayCommandDecodesWithoutTakenAt() throws {
        let json = #"{"airline":1,"loanIndex":2}"#
        let command = try JSONDecoder().decode(RepayLoanCommand.self, from: Data(json.utf8))
        #expect(command.loanIndex == 2)
        #expect(command.loanTakenAt == nil)
    }
}
