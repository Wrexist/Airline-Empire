/// Per-tick flight state machine (docs/ROUTES.md):
/// scheduled → boarding → enRoute → turnaround → removed.
/// The simulation drives every transition — no UI timers, ever.
public struct FlightOpsSystem: SimulationSystem {
    public let id = "flightOps"
    public let cadence = Cadence.everyTick

    public init() {}

    public func update(state: inout GameState, context: SimContext) {
        let ops = context.catalog.tuning.ops
        let now = context.current

        for flightID in state.orderedFlightIDs {
            guard var flight = state.flights[flightID] else { continue }
            guard var aircraft = state.aircraft[flight.aircraft] else { continue }

            switch flight.phase {
            case .scheduled:
                // A flight that could not board (grounded/busy airframe)
                // expires as a cancellation — no stale-flight pileups.
                if now >= flight.departureTime + .minutes(ops.scheduledFlightExpiryMinutes) {
                    cancel(flightID, flight: flight, aircraft: &aircraft,
                           state: &state, context: context)
                    state.aircraft[flight.aircraft] = aircraft
                    continue
                }
                // Boarding starts when it's time AND the airframe is free
                // and airworthy AND the world permits it (closed airports
                // and struck airlines board nothing; expiry cancels).
                let boardingStart = flight.departureTime + .minutes(-ops.boardingMinutes)
                let worldBlocks = state.world.isAirportClosed(flight.from, at: now)
                    || state.world.isAirportClosed(flight.to, at: now)
                    || state.world.strikeActive(for: aircraft.owner, at: now)
                if now >= boardingStart, aircraft.isReadyToFly, !worldBlocks,
                   aircraft.location == flight.from {
                    flight.phase = .boarding
                    aircraft.activeFlight = flightID
                    if flight.kind == .revenue, var route = state.routes[flight.route] {
                        // Sell from today's remaining directional demand.
                        let spec = context.catalog.aircraftType(aircraft.typeCode)!
                        let outbound = flight.from == route.origin
                        let remaining = outbound ? route.remainingOutboundToday
                                                 : route.remainingInboundToday
                        // Long haul flown less than daily also sells the days
                        // without a departure: their passengers take this one.
                        let backlog = Self.backlog(on: route, outbound: outbound,
                                                   state: state, catalog: context.catalog)
                        let sold = min(aircraft.cabin(for: spec).totalSeats, max(0, remaining) + backlog)
                        flight.passengers = sold
                        let fromToday = min(sold, max(0, remaining))
                        if outbound {
                            route.remainingOutboundToday = remaining - fromToday
                        } else {
                            route.remainingInboundToday = remaining - fromToday
                        }
                        // Connecting travellers board in their share of what
                        // is left; the last flight of the day takes the rest.
                        if var load = route.connectionsToday, sold > 0 {
                            var leg = load.direction(outbound: outbound)
                            if leg.remaining > 0, remaining > 0 {
                                let connecting = min(leg.remaining,
                                                     Int(Int64(sold) * Int64(leg.remaining) / Int64(remaining)))
                                if connecting > 0 {
                                    leg.remaining -= connecting
                                    load.set(leg, outbound: outbound)
                                    route.connectionsToday = load
                                    flight.connectingPassengers = connecting
                                    flight.connectingFare = leg.fare
                                }
                            }
                        }
                        state.routes[flight.route] = route
                    }
                }

            case .boarding:
                if now >= flight.departureTime {
                    let spec = context.catalog.aircraftType(aircraft.typeCode)!
                    let reliability = aircraft.currentReliability(
                        type: spec, tuning: context.catalog.tuning.fleet)
                    var disruptionProbability = 1 - reliability
                    disruptionProbability *= state.airlines[aircraft.owner]?.facilities(at: flight.from)
                        .technicalDisruptionMultiplier(tuning: context.catalog.tuning.airportServices) ?? 1
                    if state.isPlayer(aircraft.owner),
                       state.playerHasCapability(.networkOpsCenter) {
                        disruptionProbability *= 0.8
                    }
                    // Active storms over either endpoint raise disruption.
                    for endpoint in [flight.from, flight.to] {
                        if let airport = context.catalog.airport(endpoint),
                           let storm = state.world.activeStorm(in: airport.region, at: now) {
                            disruptionProbability += context.catalog.tuning.events
                                .stormDisruptionBoost * storm
                        }
                    }
                    disruptionProbability = min(0.95, disruptionProbability)
                    if state.rng.chance("flightOps.dispatch", probability: disruptionProbability) {
                        if state.rng.chance("flightOps.cancel",
                                            probability: ops.cancellationShareOfDisruptions) {
                            cancel(flightID, flight: flight, aircraft: &aircraft,
                                   state: &state, context: context)
                            state.aircraft[flight.aircraft] = aircraft
                            continue
                        } else {
                            let delay = Int64(state.rng.int(
                                "flightOps.delay",
                                in: ops.delayMinutesMin...ops.delayMinutesMax))
                            flight.departureTime = flight.departureTime + .minutes(delay)
                            if !flight.wasDelayed {
                                flight.wasDelayed = true
                                context.emit(.flightDelayed(id: flightID, route: flight.route,
                                                            delayMinutes: flight.delayMinutes))
                            }
                        }
                    } else {
                        flight.phase = .enRoute(actualDeparture: now)
                        if flight.kind == .revenue, flight.passengers > 0,
                           var route = state.routes[flight.route] {
                            let spec = context.catalog.aircraftType(aircraft.typeCode)!
                            let revenue: Money
                            var memo = "\(flight.passengers) pax \(flight.from)-\(flight.to)"
                            if let connecting = flight.connectingPassengers, connecting > 0,
                               let fare = flight.connectingFare {
                                // Locals pay the fare the day's passengers
                                // booked at, not whatever the fare was changed
                                // to since; connecting travellers this leg's
                                // share of theirs, priced when they booked.
                                let cabinYield = aircraft.cabin(for: spec).yieldMultiplier(tuning: context.catalog.tuning.cabin)
                                let through = Money(rounding: fare.asDouble * Double(connecting) * cabinYield)
                                revenue = Money(rounding: route.bookedFare.asDouble
                                    * Double(flight.passengers - connecting) * cabinYield) + through
                                memo += " (\(connecting) connecting)"
                                route.economicsThisMonth.connectingPassengers =
                                    (route.economicsThisMonth.connectingPassengers ?? 0) + Int64(connecting)
                                route.economicsThisMonth.connectingRevenueCents =
                                    (route.economicsThisMonth.connectingRevenueCents ?? 0) + through.cents
                            } else {
                                // At the fare the day's passengers booked at,
                                // not whatever the fare was changed to since.
                                revenue = Money(rounding: route.bookedFare.asDouble * Double(flight.passengers)
                                    * aircraft.cabin(for: spec).yieldMultiplier(tuning: context.catalog.tuning.cabin))
                            }
                            state.ledger.post(
                                airline: aircraft.owner, category: .ticketRevenue,
                                amount: revenue, at: now, memo: memo)
                            route.economicsThisMonth.revenueCents += revenue.cents
                            route.economicsThisMonth.passengers += Int64(flight.passengers)
                            state.routes[flight.route] = route
                        }
                        if flight.kind == .revenue, var route = state.routes[flight.route] {
                            // Seats on sale this month, empty departures
                            // included: the recent load factor's denominator.
                            let spec = context.catalog.aircraftType(aircraft.typeCode)!
                            route.economicsThisMonth.seatsFlown += Int64(aircraft.cabin(for: spec).totalSeats)
                            state.routes[flight.route] = route
                        }
                        context.emit(.flightDeparted(id: flightID, route: flight.route))
                    }
                }

            case .enRoute(let actualDeparture):
                if now >= actualDeparture + .minutes(flight.flightMinutes) {
                    arrive(flightID, flight: &flight, aircraft: &aircraft,
                           state: &state, context: context)
                }

            case .turnaround(let until):
                if now >= until {
                    aircraft.activeFlight = nil
                    state.flights[flightID] = nil
                    state.aircraft[flight.aircraft] = aircraft
                    Self.recordCompletion(of: flight, aircraft: aircraft,
                                          state: &state, catalog: context.catalog)
                    continue
                }
            }

            state.flights[flightID] = flight
            state.aircraft[flight.aircraft] = aircraft
        }
    }

    /// Passengers a departure on a long-haul route flown less than daily
    /// takes beyond today's: the days between its departures in this
    /// direction (`FlightSchedulingSystem.demandDaysPerDeparture`), at
    /// today's demand. None on a route flown every day.
    static func backlog(on route: Route, outbound: Bool, state: GameState,
                        catalog: ContentCatalog) -> Int {
        let days = FlightSchedulingSystem.demandDaysPerDeparture(route: route, state: state,
                                                                 catalog: catalog)
        guard days > 1 else { return 0 }
        let today = outbound ? route.demandOutboundToday : route.demandInboundToday
        return Int((Double(max(0, today)) * (days - 1)).rounded(.down))
    }

    /// The books a revenue flight closes when it is done: route stats, the
    /// airline's day, and the player's progression counters (which missions
    /// and contracts measure). Revenue and costs were posted at departure
    /// and arrival. Shared with `CloseRouteCommand`, which ends a flight's
    /// turnaround early and used to delete it with none of this recorded.
    static func recordCompletion(of flight: Flight, aircraft: Aircraft,
                                 state: inout GameState, catalog: ContentCatalog) {
        guard flight.kind == .revenue, var route = state.routes[flight.route] else { return }
        route.stats.flightsCompleted += 1
        route.stats.passengersCarried += Int64(flight.passengers)
        let spec = catalog.aircraftType(aircraft.typeCode)!
        route.stats.seatsFlown += Int64(aircraft.cabin(for: spec).totalSeats)
        if flight.wasDelayed {
            route.stats.flightsDelayed += 1
            route.stats.totalDelayMinutes += flight.delayMinutes
        }
        state.routes[flight.route] = route
        if var airline = state.airlines[aircraft.owner] {
            airline.opsToday.completed += 1
            if flight.wasDelayed { airline.opsToday.delayed += 1 }
            let isPlayer = airline.kind == .player
            state.airlines[aircraft.owner] = airline
            if isPlayer {
                state.progression.counters.flightsCompleted += 1
                state.progression.counters.passengersCarried += Int64(flight.passengers)
            }
        }
    }

    private func cancel(_ flightID: FlightID, flight: Flight, aircraft: inout Aircraft,
                        state: inout GameState, context: SimContext) {
        if aircraft.activeFlight == flightID { aircraft.activeFlight = nil }
        state.flights[flightID] = nil
        if flight.kind == .revenue, var route = state.routes[flight.route] {
            route.stats.flightsCancelled += 1
            // Seats sold at boarding go back to the day's demand. They used
            // to vanish with the flight, so a cancellation also emptied the
            // market for every later departure that day. Only within the day
            // of the sale: boarding cannot begin before the scheduled
            // departure less the boarding window, so if that instant is
            // today the sale was today; once the day has rolled, demand has
            // been recomputed and those passengers are not owed to it.
            let earliestSale = flight.scheduledDeparture
                + .minutes(-context.catalog.tuning.ops.boardingMinutes)
            if flight.passengers > 0, earliestSale.dayIndex == context.current.dayIndex {
                if flight.from == route.origin {
                    route.remainingOutboundToday = min(
                        route.demandOutboundToday,
                        route.remainingOutboundToday + flight.passengers)
                } else {
                    route.remainingInboundToday = min(
                        route.demandInboundToday,
                        route.remainingInboundToday + flight.passengers)
                }
                // Its connecting travellers go back to the day's connections.
                if let connecting = flight.connectingPassengers, connecting > 0, var load = route.connectionsToday {
                    let outbound = flight.from == route.origin
                    var leg = load.direction(outbound: outbound)
                    leg.remaining = min(leg.booked, leg.remaining + connecting)
                    load.set(leg, outbound: outbound)
                    route.connectionsToday = load
                }
            }
            state.routes[flight.route] = route
        }
        if flight.kind == .revenue, var airline = state.airlines[aircraft.owner] {
            airline.opsToday.cancelled += 1
            state.airlines[aircraft.owner] = airline
        }
        context.emit(.flightCancelled(id: flightID, route: flight.route))
    }

    private func arrive(_ flightID: FlightID, flight: inout Flight,
                        aircraft: inout Aircraft, state: inout GameState,
                        context: SimContext) {
        let catalog = context.catalog
        let ops = catalog.tuning.ops
        let spec = catalog.aircraftType(aircraft.typeCode)!

        aircraft.location = flight.to
        let blockHours = Double(flight.flightMinutes) / 60
        aircraft.totalFlightHours += blockHours
        aircraft.condition = max(0, aircraft.condition - blockHours * ops.wearPerFlightHour)

        // Operating costs, posted by category so route P&L stays explainable.
        let owner = aircraft.owner
        let fuelTons = spec.fuelBurnKgPerKm * Double(flight.distanceKm) / 1000
        var effectiveFuelPrice = state.world.fuelPricePerTon.asDouble
        if state.isPlayer(owner), state.playerHasCapability(.fuelHedging) {
            // Hedged: pay at most 105% of the base price.
            let cap = catalog.tuning.ops.baseFuelPricePerTon.asDouble * 1.05
            effectiveFuelPrice = min(effectiveFuelPrice, cap)
        }
        let fuelCost = Money(rounding: fuelTons * effectiveFuelPrice)
        state.ledger.post(airline: owner, category: .fuel, amount: -fuelCost,
                          at: context.current, memo: "Fuel \(flight.from)-\(flight.to)")

        // Movements are charged for what landed: the airport's quoted fee
        // scales with the aircraft's seats (AE-040 — a 68-seat turboprop
        // paid the same as a 180-seat narrowbody and could not clear its
        // fees on any route in the world, docs/FEE_ECONOMY_BASELINE.md).
        var fees = Money.zero
        if let fromSpec = catalog.airport(flight.from) {
            fees = fees + fromSpec.movementFee(for: spec, ops: ops)
        }
        if let toSpec = catalog.airport(flight.to) {
            fees = fees + toSpec.movementFee(for: spec, ops: ops)
            fees = fees + toSpec.passengerFee * Int64(flight.passengers)
        }
        state.ledger.post(airline: owner, category: .airportFees, amount: -fees,
                          at: context.current, memo: "Fees \(flight.from)-\(flight.to)")

        let crewFactor = state.routes[flight.route].map { state.crewCostFactor(on: $0, catalog: catalog) } ?? 1
        let crewCost = Money(rounding: blockHours * crewFactor
            * (Double(spec.crewCockpit) * ops.crewCostPerBlockHourCockpit.asDouble
               + Double(spec.crewCabin) * ops.crewCostPerBlockHourCabin.asDouble))
        state.ledger.post(airline: owner, category: .crewCosts, amount: -crewCost,
                          at: context.current, memo: "Crew \(flight.from)-\(flight.to)")

        // Onboard service cost per passenger by the airline's tier. It
        // attaches to the flight, so it is part of the route's direct costs.
        var serviceCost = Money.zero
        if flight.kind == .revenue, flight.passengers > 0,
           let airline = state.airlines[owner] {
            let perPax = catalog.tuning.reputation.serviceCostPerPax(airline.serviceTier)
                + aircraft.cabin(for: spec).serviceCostPerPassenger(tuning: catalog.tuning.cabin)
            serviceCost = perPax * Int64(flight.passengers)
            state.ledger.post(airline: owner, category: .passengerService,
                              amount: -serviceCost, at: context.current,
                              memo: "Service \(flight.from)-\(flight.to)")
        }

        if var route = state.routes[flight.route] {
            route.economicsThisMonth.fuelCents += fuelCost.cents
            route.economicsThisMonth.feesCents += fees.cents
            route.economicsThisMonth.crewCents += crewCost.cents
            route.economicsThisMonth.serviceCents += serviceCost.cents
            state.routes[flight.route] = route
        }

        let until = context.current + .minutes(state.turnaroundMinutes(
            spec: spec, airline: owner, at: flight.to, tuning: catalog.tuning.airportServices))
        flight.phase = .turnaround(until: until)
        context.emit(.flightArrived(id: flightID, route: flight.route,
                                    delayMinutes: flight.delayMinutes))
    }
}
