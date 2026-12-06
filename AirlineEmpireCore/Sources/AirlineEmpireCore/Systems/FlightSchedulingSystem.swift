/// Daily schedule materialization (docs/ROUTES.md): turns each route's
/// frequency + assigned aircraft into concrete `Flight` entities for the
/// day just started. Runs before `FlightOpsSystem` in the pipeline.
///
/// Deterministic by construction: routes in sorted order, aircraft in
/// sorted order, arithmetic-only departure times.
public struct FlightSchedulingSystem: SimulationSystem {
    public let id = "flightScheduling"
    public let cadence = Cadence.daily

    public init() {}

    public func update(state: inout GameState, context: SimContext) {
        let ops = context.catalog.tuning.ops
        let dayStart = SimTime(rawMinutes: state.clock.now.dayIndex * GameCalendar.minutesPerDay)
        // Read before today's flights exist: where yesterday's plan leaves
        // each aircraft once its pending legs have flown.
        let pendingEnds = Self.pendingDestinations(state: state)

        for routeID in state.orderedRouteIDs {
            let route = state.routes[routeID]!
            let window = state.operatingWindow(for: route, catalog: context.catalog)

            // Aircraft able to fly today, in deterministic order, each timed
            // by its own type: block time, turnaround (a crew base stretches
            // the day its crews work) and how many rotations fit the window.
            // A mixed-type route used to time every airframe by its first
            // aircraft, so a jet behind a turboprop flew — and paid crews
            // for — turboprop block times, and the reverse paid too little.
            var usable: [Rotation] = []
            for aircraftID in route.assignedAircraft.sorted() {
                guard let aircraft = state.aircraft[aircraftID],
                      let spec = context.catalog.aircraftType(aircraft.typeCode),
                      Self.fliesToday(aircraft, fleet: context.catalog.tuning.fleet, now: state.clock.now)
                else { continue }
                if aircraft.location == route.origin || aircraft.location == route.destination {
                    let flightMinutes = Self.flightMinutes(distanceKm: route.distanceKm,
                                                           cruiseSpeedKmh: spec.cruiseSpeedKmh,
                                                           overheadMinutes: ops.flightOverheadMinutes)
                    let turnaround = state.turnaroundMinutes(spec: spec, airline: route.airline)
                    usable.append(Rotation(
                        aircraft: aircraftID, flightMinutes: flightMinutes, turnaround: turnaround,
                        capacity: Self.roundTripsPerAircraftPerDay(
                            distanceKm: route.distanceKm, spec: spec, ops: ops,
                            operatingMinutes: window.minutes, turnaroundMinutes: turnaround)))
                } else if aircraft.activeFlight == nil,
                          !hasPendingFlight(aircraftID, state: state) {
                    // Reposition with a real ferry flight to the route.
                    scheduleFerry(for: aircraftID, route: route,
                                  dayStart: dayStart, ops: ops,
                                  state: &state, context: context)
                }
            }
            guard !usable.isEmpty else { continue }

            // Round-robin trips across aircraft, each capped at what its own
            // type can rotate; back-to-back rotations from the start of the
            // operating day. With one type this is the plain round-robin.
            let totalTrips = min(route.dailyRoundTrips, usable.reduce(0) { $0 + $1.capacity })
            guard totalTrips > 0 else { continue }
            var tripsFor = [Int](repeating: 0, count: usable.count)
            var assigned = 0
            while assigned < totalTrips {
                for index in usable.indices where assigned < totalTrips
                    && tripsFor[index] < usable[index].capacity {
                    tripsFor[index] += 1
                    assigned += 1
                }
            }
            for (index, rotation) in usable.enumerated() {
                let trips = tripsFor[index]
                guard trips > 0 else { continue }
                let aircraftID = rotation.aircraft
                let flightMinutes = rotation.flightMinutes
                let roundTripBlock = 2 * (flightMinutes + rotation.turnaround)
                // The day starts where the aircraft will be, not where it
                // stands at midnight. A full day of back-to-back rotations
                // ends after midnight — each leg boards on the tick its
                // aircraft frees up and leaves a tick later, and arrivals and
                // turnarounds round up to whole ticks — so the last leg is
                // often still airborne here and `location` is the airport it
                // left. Planning from there put the first departure at the
                // wrong end, where it expired as a cancellation at 10:00 on
                // every day the route flew its full frequency.
                let startsAt = pendingEnds[aircraftID] ?? state.aircraft[aircraftID]!.location
                let startsAtOrigin = startsAt == route.origin
                for tripIndex in 0..<trips {
                    let base = dayStart + .minutes(
                        window.startMinute + Int64(tripIndex) * roundTripBlock)
                    let (firstFrom, firstTo) = startsAtOrigin
                        ? (route.origin, route.destination)
                        : (route.destination, route.origin)
                    makeFlight(route: route, aircraft: aircraftID, from: firstFrom,
                               to: firstTo, departure: base,
                               flightMinutes: flightMinutes, state: &state)
                    makeFlight(route: route, aircraft: aircraftID, from: firstTo,
                               to: firstFrom,
                               departure: base + .minutes(flightMinutes + rotation.turnaround),
                               flightMinutes: flightMinutes, state: &state)
                }
            }
        }
    }

    /// One airframe's day on a route, timed by its own type.
    private struct Rotation {
        let aircraft: AircraftID
        let flightMinutes: Int64
        let turnaround: Int64
        /// Round trips this airframe can fly in the route's window.
        let capacity: Int
    }

    /// How many round trips one airframe of `spec` can fly on a route of this
    /// length in one operating day — the figure the materialisation above
    /// caps a route's frequency with. Public so that a planner (the AI, a
    /// screen) can ask "can this route use another aircraft?" with the
    /// scheduler's own arithmetic rather than a second copy of it.
    ///
    /// `operatingMinutes` and `turnaroundMinutes` default to the standard day
    /// and the type's turnaround; a crew base and the turnaround programme
    /// change them for one airline (see `rotationsPerDay`).
    public static func roundTripsPerAircraftPerDay(distanceKm: Int, spec: AircraftTypeSpec,
                                                   ops: OpsTuning,
                                                   operatingMinutes: Int64? = nil,
                                                   turnaroundMinutes: Int64? = nil) -> Int {
        let flightMinutes = flightMinutes(distanceKm: distanceKm,
                                          cruiseSpeedKmh: spec.cruiseSpeedKmh,
                                          overheadMinutes: ops.flightOverheadMinutes)
        let roundTripBlock = 2 * (flightMinutes + (turnaroundMinutes ?? Int64(spec.turnaroundMinutes)))
        return max(0, Int((operatingMinutes ?? ops.operatingDayMinutes) / roundTripBlock))
    }

    /// Minutes one round trip of `spec` on `route` holds an airframe for the
    /// route's operator: two legs and two turnarounds — the block the
    /// materialisation above plans each rotation in.
    public static func roundTripMinutes(spec: AircraftTypeSpec, on route: Route,
                                        state: GameState, catalog: ContentCatalog) -> Int64 {
        let minutes = flightMinutes(distanceKm: route.distanceKm,
                                    cruiseSpeedKmh: spec.cruiseSpeedKmh,
                                    overheadMinutes: catalog.tuning.ops.flightOverheadMinutes)
        return 2 * (minutes + state.turnaroundMinutes(spec: spec, airline: route.airline))
    }

    /// Round trips one airframe of `spec` could fly on `route` in a day for
    /// the route's operator: the route's own operating window (a crew base
    /// lengthens it) and the operator's turnaround, as `update` plans them.
    ///
    /// Zero means a single round trip does not fit the day, so an aircraft
    /// assigned there is never given a flight while its lease, payroll and
    /// checks keep billing. Range alone allowed that for every long-haul
    /// type past roughly 6,500 km; `AssignAircraftToRouteCommand` now
    /// refuses it, and the assignment picker says why.
    public static func roundTripsPerDay(spec: AircraftTypeSpec, on route: Route,
                                        state: GameState, catalog: ContentCatalog) -> Int {
        roundTripsPerAircraftPerDay(
            distanceKm: route.distanceKm, spec: spec, ops: catalog.tuning.ops,
            operatingMinutes: state.operatingWindow(for: route, catalog: catalog).minutes,
            turnaroundMinutes: state.turnaroundMinutes(spec: spec, airline: route.airline))
    }

    /// Round trips per day a route's assigned airframes can fly at most,
    /// whatever its frequency: every assigned airframe not still on order,
    /// each at its own type's capacity in the route's operating window — the
    /// sum `update` caps the day with. Zero with nothing assigned.
    public static func rotationCapacity(route: Route, state: GameState,
                                        catalog: ContentCatalog) -> Int {
        route.assignedAircraft.sorted().reduce(0) { total, id in
            guard let aircraft = state.aircraft[id], !aircraft.status.isOnOrder,
                  let spec = catalog.aircraftType(aircraft.typeCode) else { return total }
            return total + roundTripsPerDay(spec: spec, on: route, state: state, catalog: catalog)
        }
    }

    /// The round trips a route actually offers a day: its frequency, capped
    /// by what its airframes can rotate (`rotationCapacity`) — the same cap
    /// `update` materialises the day with.
    ///
    /// The demand engine prices a route's schedule with this. It used the
    /// requested frequency, so twenty round trips asked of one aeroplane
    /// that can fly three bought the schedule quality of twenty — while
    /// flying three and holding the slots of twenty.
    public static func flyableRoundTrips(route: Route, state: GameState,
                                         catalog: ContentCatalog) -> Int {
        min(route.dailyRoundTrips, rotationCapacity(route: route, state: state, catalog: catalog))
    }

    /// Whether the aircraft will be airworthy when today's flying starts.
    /// `FleetSystem` runs after the scheduler on the same tick: an aircraft
    /// whose check finishes today flies today, and one whose wear will send
    /// it to the hangar today gets no flights — scheduling it left a day of
    /// legs that could not board and expired as cancellations.
    public static func fliesToday(_ aircraft: Aircraft, fleet: FleetTuning, now: SimTime) -> Bool {
        switch aircraft.status {
        case .active:
            return max(0, aircraft.condition - fleet.dailyConditionDecay) >= fleet.maintenanceConditionThreshold
        case .inMaintenance(let until):
            return until <= now
        case .ordered:
            return false
        }
    }

    /// Round trips the scheduler allots one airframe on a route: the type's
    /// daily maximum, capped by the aircraft's even share of the route's
    /// requested frequency. The same arithmetic that materialises the
    /// schedule, exposed so a read model can size a check interval without a
    /// second copy of it.
    public static func rotationsPerDay(route: Route, aircraftID: AircraftID,
                                       state: GameState, spec: AircraftTypeSpec,
                                       ops: OpsTuning,
                                       facilities: AirportFacilityTuning = .standard) -> Int? {
        let active = route.assignedAircraft.sorted()
            .compactMap { state.aircraft[$0] }.filter(\.isOperational)
        guard let index = active.firstIndex(where: { $0.id == aircraftID }) else { return nil }
        let maximum = roundTripsPerAircraftPerDay(
            distanceKm: route.distanceKm, spec: spec, ops: ops,
            operatingMinutes: state.hasCrewBase(on: route)
                ? OperatingWindow.withCrewBase(ops, tuning: facilities).minutes : nil,
            turnaroundMinutes: state.turnaroundMinutes(spec: spec, airline: route.airline))
        return min(maximum, max(0, (route.dailyRoundTrips + active.count - 1 - index) / active.count))
    }

    /// Block hours that airframe flies per day at those rotations.
    public static func blockHoursPerDay(route: Route, aircraftID: AircraftID,
                                        state: GameState, spec: AircraftTypeSpec,
                                        ops: OpsTuning,
                                        facilities: AirportFacilityTuning = .standard) -> Double? {
        guard let rotations = rotationsPerDay(route: route, aircraftID: aircraftID,
                                              state: state, spec: spec, ops: ops,
                                              facilities: facilities)
        else { return nil }
        let minutes = flightMinutes(distanceKm: route.distanceKm,
                                    cruiseSpeedKmh: spec.cruiseSpeedKmh,
                                    overheadMinutes: ops.flightOverheadMinutes)
        return Double(rotations * 2) * Double(minutes) / 60
    }

    /// Cruise time + fixed overhead, whole minutes.
    static func flightMinutes(distanceKm: Int, cruiseSpeedKmh: Int,
                              overheadMinutes: Int64) -> Int64 {
        Int64((Double(distanceKm) / Double(cruiseSpeedKmh) * 60).rounded()) + overheadMinutes
    }

    private func hasPendingFlight(_ aircraftID: AircraftID, state: GameState) -> Bool {
        state.flights.values.contains { $0.aircraft == aircraftID }
    }

    /// The airport each aircraft's latest pending flight lands at, for the
    /// aircraft that have one. Flights in id order and a strict comparison
    /// keep the pick deterministic should two share a departure time.
    static func pendingDestinations(state: GameState) -> [AircraftID: AirportCode] {
        var latest: [AircraftID: Flight] = [:]
        for flightID in state.orderedFlightIDs {
            guard let flight = state.flights[flightID] else { continue }
            if let known = latest[flight.aircraft],
               known.scheduledDeparture > flight.scheduledDeparture { continue }
            latest[flight.aircraft] = flight
        }
        return latest.mapValues { $0.to }
    }

    /// The airframe's own type flies its ferry, to whichever end of the route
    /// is nearer and within its range (the origin on a tie). The ferry used
    /// to take the range and speed of the route's first aircraft, and always
    /// headed for the origin — so an aircraft the destination was within
    /// reach of stayed put, silently, for good.
    private func scheduleFerry(for aircraftID: AircraftID, route: Route,
                               dayStart: SimTime, ops: OpsTuning,
                               state: inout GameState, context: SimContext) {
        let aircraft = state.aircraft[aircraftID]!
        guard let spec = context.catalog.aircraftType(aircraft.typeCode),
              let target = Self.ferryTarget(for: aircraft, route: route,
                                            catalog: context.catalog)
        else { return } // neither end in range: assignment refuses this now
        let minutes = Self.flightMinutes(distanceKm: target.distanceKm,
                                         cruiseSpeedKmh: spec.cruiseSpeedKmh,
                                         overheadMinutes: ops.flightOverheadMinutes)
        let id = state.meta.idAllocator.allocateFlightID()
        state.flights[id] = Flight(
            id: id, route: route.id, aircraft: aircraftID, kind: .ferry,
            from: aircraft.location, to: target.airport, distanceKm: target.distanceKm,
            flightMinutes: minutes,
            scheduledDeparture: dayStart + .minutes(ops.operatingDayStartMinute))
    }

    /// The end of `route` an aircraft standing away from it would ferry to:
    /// the nearer end within its own type's range (the origin on a tie), and
    /// the ferry's length. Nil when neither end is in range — such an
    /// aircraft can never reach the route, and `AssignAircraftToRouteCommand`
    /// refuses it (`route.unreachableFromLocation`); before, it was accepted,
    /// never flew, billed its lease, payroll and checks, and still counted
    /// toward the route's capacity and demand.
    public static func ferryTarget(for aircraft: Aircraft, route: Route,
                                   catalog: ContentCatalog) -> (airport: AirportCode, distanceKm: Int)? {
        guard let spec = catalog.aircraftType(aircraft.typeCode),
              let from = catalog.airport(aircraft.location) else { return nil }
        var nearest: (airport: AirportCode, distanceKm: Int)?
        for end in [route.origin, route.destination] {
            guard let airport = catalog.airport(end) else { continue }
            let distance = Geo.distanceKm(from: from.coordinate, to: airport.coordinate)
            guard distance <= spec.rangeKm else { continue }
            if let best = nearest, best.distanceKm <= distance { continue }
            nearest = (end, distance)
        }
        return nearest
    }

    /// Whether an aircraft can get to `route` from where it stands: it is at
    /// either end already, or one end is within a ferry's range.
    public static func canReach(_ aircraft: Aircraft, route: Route,
                                catalog: ContentCatalog) -> Bool {
        route.servesAirport(aircraft.location)
            || ferryTarget(for: aircraft, route: route, catalog: catalog) != nil
    }

    private func makeFlight(route: Route, aircraft: AircraftID, from: AirportCode,
                            to: AirportCode, departure: SimTime,
                            flightMinutes: Int64, state: inout GameState) {
        let id = state.meta.idAllocator.allocateFlightID()
        state.flights[id] = Flight(
            id: id, route: route.id, aircraft: aircraft, kind: .revenue,
            from: from, to: to, distanceKm: route.distanceKm,
            flightMinutes: flightMinutes, scheduledDeparture: departure)
    }
}
