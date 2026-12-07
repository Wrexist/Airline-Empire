/// Monthly airline economics (docs/ECONOMY.md): overhead & payroll, loan
/// service. Runs after fleet billing on the month boundary.
public struct EconomySystem: SimulationSystem {
    public let id = "economy"
    public let cadence = Cadence.monthly

    public init() {}

    public func update(state: inout GameState, context: SimContext) {
        let tuning = context.catalog.tuning.finance
        for airlineID in state.orderedAirlineIDs {
            var airline = state.airlines[airlineID]!
            guard airline.status == .active else { continue }

            // Payroll & overhead scale with the operation's size. An aircraft
            // still on order has no crew yet, so it draws no payroll.
            let fleetCount = Int64(state.fleet(of: airlineID).filter { !$0.status.isOnOrder }.count)
            let routeCount = Int64(state.routes(of: airlineID).count)
            let salaries = tuning.payrollPerAircraftMonthly * fleetCount
                + tuning.payrollPerRouteMonthly * routeCount
            if salaries > .zero {
                state.ledger.post(airline: airlineID, category: .salaries,
                                  amount: -salaries, at: context.current, memo: "Payroll")
            }
            state.ledger.post(airline: airlineID, category: .overhead,
                              amount: -tuning.overheadBaseMonthly, at: context.current,
                              memo: "Company overhead")

            // Station upkeep: every building open at each airport.
            for airport in (airline.airportFacilities ?? [:]).keys.sorted() {
                let cost = airline.facilities(at: airport).monthlyCost(tuning: context.catalog.tuning.airportServices)
                if cost > .zero {
                    state.ledger.post(airline: airlineID, category: .overhead, amount: -cost,
                        at: context.current, memo: "\(airport.raw) airport services")
                }
            }

            // Loan service: interest + principal from the fixed annuity.
            var remainingLoans: [Loan] = []
            for var loan in airline.loans {
                // Drawn on this boundary's own tick: its first period has
                // not begun, so nothing is due until the next boundary. It
                // used to pay a full month the minute it was drawn.
                if loan.takenAt >= context.current {
                    remainingLoans.append(loan)
                    continue
                }
                // Interest for the part of the closed month the loan was
                // held; a full month for every loan drawn before it began,
                // which is every period after the first. The principal
                // portion stays the annuity's scheduled one, so a late draw
                // pays less interest and the schedule itself is unchanged.
                let scheduledInterest = loan.principalRemaining.asDouble * loan.monthlyRate
                let interest = Money(rounding: scheduledInterest * loan.heldFraction(
                    ofMonthEndingAt: context.current, startYear: state.meta.startYear))
                let principalDue = min(loan.principalRemaining,
                                       max(.zero, loan.monthlyPayment
                                           - Money(rounding: scheduledInterest)))
                state.ledger.post(airline: airlineID, category: .loanInterest,
                                  amount: -interest, at: context.current, memo: "Loan interest")
                state.ledger.post(airline: airlineID, category: .loanPrincipal,
                                  amount: -principalDue, at: context.current,
                                  memo: "Loan principal")
                loan.principalRemaining = loan.principalRemaining - principalDue
                loan.monthsRemaining = max(0, loan.monthsRemaining - 1)
                // A residual from annuity rounding settles with the final
                // scheduled payment.
                if loan.monthsRemaining == 0 && loan.principalRemaining > .zero {
                    state.ledger.post(airline: airlineID, category: .loanPrincipal,
                                      amount: -loan.principalRemaining, at: context.current,
                                      memo: "Loan settlement")
                    loan.principalRemaining = .zero
                }
                if loan.principalRemaining > .zero {
                    remainingLoans.append(loan)
                }
            }
            airline.loans = remainingLoans
            state.airlines[airlineID] = airline
        }
    }
}

/// Daily solvency watch (docs/GAME_DESIGN.md §5): sustained deep overdraft
/// forces administration (fire-sale restructuring with a creditor haircut);
/// a second failure — or one that restructuring cannot fix — collapses the
/// airline for good.
public struct SolvencySystem: SimulationSystem {
    public let id = "solvency"
    public let cadence = Cadence.daily

    public init() {}

    public func update(state: inout GameState, context: SimContext) {
        let tuning = context.catalog.tuning.finance
        for airlineID in state.orderedAirlineIDs {
            var airline = state.airlines[airlineID]!
            guard airline.status == .active else { continue }
            let balance = state.ledger.balance(of: airlineID)
            if balance.cents < tuning.overdraftFloorCents {
                airline.daysInsolvent += 1
            } else {
                airline.daysInsolvent = 0
            }
            guard airline.daysInsolvent >= tuning.administrationGraceDays else {
                state.airlines[airlineID] = airline
                continue
            }

            if airline.administrationCount >= 1 {
                collapse(&airline, state: &state, context: context)
            } else {
                administer(&airline, state: &state, context: context)
                // Restructuring must actually restore solvency; if even the
                // fire sale could not, the airline is finished.
                if state.ledger.balance(of: airlineID).cents < tuning.overdraftFloorCents {
                    collapse(&airline, state: &state, context: context)
                }
            }
            state.airlines[airlineID] = airline
        }
    }

    /// Administration: the administrator sheds operations until the books
    /// balance; creditors write off part of the debt.
    ///
    /// It used to sell only *unassigned owned* aircraft and never touch a
    /// lease. An airline in trouble is flying everything it has, so there
    /// was nothing to sell, the balance stayed under the floor and the same
    /// update collapsed it — the "second chance" only ever reached airlines
    /// that had parked their fleet. Now, in this order:
    ///
    /// 1. idle leased airframes go back to the lessor with no early-return
    ///    penalty: they earn nothing and bill every month;
    /// 2. idle owned airframes are fire-sold;
    /// 3. route by route, weakest last closed month first, each airframe is
    ///    taken off its route — owned ones fire-sold, leased ones returned
    ///    without penalty.
    ///
    /// Selling stops the moment the balance is back at zero, so the
    /// stronger routes keep flying; a route left with no aircraft closes. An airframe working a flight (boarding
    /// to the end of its turnaround) is left alone, as unassigning it would
    /// be refused. Every list is in id or route order, so the same world
    /// always sheds the same aeroplanes.
    private func administer(_ airline: inout Airline, state: inout GameState,
                            context: SimContext) {
        let tuning = context.catalog.tuning.finance
        airline.administrationCount += 1
        airline.daysInsolvent = 0

        let free = state.fleet(of: airline.id).filter { $0.activeFlight == nil }
        let freeIDs = Set(free.map(\.id))
        let idle = free.filter { $0.assignedRoute == nil }
        var shed = idle.filter { $0.ownership.isLeased }.map(\.id)
            + idle.filter { !$0.ownership.isLeased }.map(\.id)
        let weakestFirst = state.routes(of: airline.id).sorted {
            let (a, b) = ($0.economicsLastMonth.directOperatingProfit,
                          $1.economicsLastMonth.directOperatingProfit)
            return a != b ? a < b : $0.id < $1.id
        }
        for route in weakestFirst {
            shed += route.assignedAircraft.sorted().filter { freeIDs.contains($0) }
        }

        for aircraftID in shed {
            guard state.ledger.balance(of: airline.id) < .zero else { break }
            guard let aircraft = state.aircraft[aircraftID],
                  let spec = context.catalog.aircraftType(aircraft.typeCode) else { continue }
            switch aircraft.ownership {
            case .owned:
                let value = FleetEconomics.saleValue(
                    type: spec, ageYears: aircraft.ageYears, condition: aircraft.condition,
                    tuning: context.catalog.tuning.fleet)
                let proceeds = Money(rounding: value.asDouble * tuning.fireSalePriceFactor)
                state.ledger.post(airline: airline.id, category: .aircraftSale,
                                  amount: proceeds, at: context.current,
                                  memo: "Fire sale, \(spec.model)")
                // The airline rides on the event: `release` deletes the
                // aircraft this tick, so the feed cannot find its owner.
                context.emit(.aircraftSold(id: aircraftID, proceeds: proceeds,
                                           airline: airline.id))
            case .leased:
                // The administrator hands the airframe back; the lessor
                // waives the early-return penalty rather than rank behind
                // the other creditors for it.
                context.emit(.leaseReturned(id: aircraftID, penalty: .zero,
                                            airline: airline.id))
            }
            Self.release(aircraft, state: &state)
        }

        // A route the shedding emptied would go on holding its slots at both
        // ends and drawing route payroll with nothing to fly it, so it
        // closes as the player's own closure would: flights, slots, the
        // progression it counted toward, the market-left record. A route the
        // airline had already left without aircraft is its own choice and
        // stays.
        for route in weakestFirst where !route.assignedAircraft.isEmpty {
            guard let now = state.routes[route.id], now.assignedAircraft.isEmpty else { continue }
            CloseRouteCommand(airline: airline.id, route: route.id)
                .apply(state: &state, context: context)
        }

        airline.reputation.applyScar(
            factor: context.catalog.tuning.reputation.administrationScar)
        airline.loans = airline.loans.map { loan in
            var restructured = loan
            let forgiven = Money(rounding: loan.principalRemaining.asDouble
                * tuning.administrationHaircut)
            restructured.principalRemaining = loan.principalRemaining - forgiven
            if restructured.monthsRemaining > 0 {
                restructured.monthlyPayment = CreditMath.annuityPayment(
                    principal: restructured.principalRemaining,
                    monthlyRate: loan.monthlyRate,
                    months: restructured.monthsRemaining)
            }
            return restructured
        }
        context.emit(.airlineEnteredAdministration(id: airline.id))
    }

    /// Takes a shed airframe off the books: off its route, its pending
    /// flights dropped (it has no live one — only free airframes are shed),
    /// then gone, so no route or flight is left pointing at it.
    private static func release(_ aircraft: Aircraft, state: inout GameState) {
        if let routeID = aircraft.assignedRoute, var route = state.routes[routeID] {
            route.assignedAircraft.removeAll { $0 == aircraft.id }
            state.routes[routeID] = route
        }
        for flightID in state.orderedFlightIDs
        where state.flights[flightID]?.aircraft == aircraft.id {
            state.flights[flightID] = nil
        }
        state.aircraft[aircraft.id] = nil
    }

    /// Terminal failure: routes close (slots freed, flights cancelled),
    /// leased aircraft return, owned aircraft liquidate, debt dies with the
    /// company.
    private func collapse(_ airline: inout Airline, state: inout GameState,
                          context: SimContext) {
        for route in state.routes(of: airline.id) {
            for flightID in state.orderedFlightIDs {
                guard let flight = state.flights[flightID], flight.route == route.id
                else { continue }
                if var aircraft = state.aircraft[flight.aircraft],
                   aircraft.activeFlight == flightID {
                    aircraft.activeFlight = nil
                    state.aircraft[flight.aircraft] = aircraft
                }
                state.flights[flightID] = nil
            }
            let movements = Route.dailySlotMovements(roundTrips: route.dailyRoundTrips)
            _ = state.world.releaseSlots(airline: airline.id, airport: route.origin,
                                         count: movements)
            _ = state.world.releaseSlots(airline: airline.id, airport: route.destination,
                                         count: movements)
            state.routes[route.id] = nil
            // A collapse empties markets the same way a closure does, and
            // the record must say so: the feed only ever carried the
            // collapse itself, never which city pairs it freed.
            state.world.recordMarketMove(MarketMove(
                at: state.clock.now, airline: airline.id, origin: route.origin,
                destination: route.destination, kind: .left))
            context.emit(.marketLeft(airline: airline.id, origin: route.origin,
                                     destination: route.destination))
        }
        for aircraft in state.fleet(of: airline.id) {
            state.aircraft[aircraft.id] = nil
        }
        airline.loans = []
        airline.status = .collapsed
        airline.daysInsolvent = 0
        context.emit(.airlineCollapsed(id: airline.id))
    }
}

/// Month-boundary statement rollup. Runs BEFORE the month's new billings in
/// the pipeline so a closed statement contains exactly the previous month's
/// postings (deviation from the doc's #11 slot, documented in ECONOMY.md).
public struct StatementRollupSystem: SimulationSystem {
    public let id = "statementRollup"
    public let cadence = Cadence.monthly

    public init() {}

    public func update(state: inout GameState, context: SimContext) {
        let tuning = context.catalog.tuning.finance
        // The month that just ended.
        let closed = GameCalendar.date(at: context.previous, startYear: state.meta.startYear)

        for airlineID in state.orderedAirlineIDs {
            let totals = state.ledger.drainMonthAccumulator(for: airlineID)
            guard !totals.isEmpty else { continue }
            let statement = MonthlyStatement(year: closed.year, month: closed.month,
                                             byCategory: totals)
            state.finance.append(statement, for: airlineID,
                                 keeping: tuning.statementHistoryMonths)
            context.emit(.statementClosed(airline: airlineID, year: closed.year,
                                          month: closed.month,
                                          netProfit: statement.netProfit))
        }

        for routeID in state.orderedRouteIDs {
            var route = state.routes[routeID]!
            route.economicsLastMonth = route.economicsThisMonth
            route.economicsThisMonth = RouteMonthEconomics()
            state.routes[routeID] = route
        }

        // Each hub's connecting travellers, closed with the routes.
        for airlineID in state.orderedAirlineIDs {
            guard var tallies = state.airlines[airlineID]?.hubTransfers else { continue }
            for hub in tallies.keys.sorted() { tallies[hub]?.closeMonth() }
            state.airlines[airlineID]?.hubTransfers = tallies
        }
    }
}
