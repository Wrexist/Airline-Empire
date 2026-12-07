/// Daily reputation evolution (docs/GAME_DESIGN.md §4.10): measures the
/// day's operations, fleet comfort, service tier, and price positioning,
/// then drifts each component toward what the airline actually delivers.
public struct ReputationSystem: SimulationSystem {
    public let id = "reputation"
    public let cadence = Cadence.daily

    public init() {}

    public func update(state: inout GameState, context: SimContext) {
        let tuning = context.catalog.tuning.reputation

        for airlineID in state.orderedAirlineIDs {
            var airline = state.airlines[airlineID]!
            guard airline.status == .active else { continue }

            // Operations: only days with flights teach anything.
            let ops = airline.opsToday
            if ops.flights > 0 {
                let completion = Double(ops.completed) / Double(ops.flights)
                Reputation.drift(&airline.reputation.reliability,
                                 toward: completion, rate: tuning.driftRate)
                if ops.completed > 0 {
                    let onTime = Double(ops.completed - min(ops.delayed, ops.completed))
                        / Double(ops.completed)
                    Reputation.drift(&airline.reputation.punctuality,
                                     toward: onTime, rate: tuning.driftRate)
                }
            }
            airline.opsToday = DailyOps()

            // Service drifts toward the tier the airline pays for
            // (+ ground-experience capability bump for the player).
            let serviceTarget = Self.serviceTarget(
                for: airline.serviceTier, isPlayer: airline.kind == .player,
                hasGroundExperience: state.playerHasCapability(.groundExperience),
                tuning: tuning)
            Reputation.drift(&airline.reputation.service,
                             toward: serviceTarget, rate: tuning.driftRate)

            // Comfort: seat-weighted hardware quality of the cabins
            // passengers actually sit in, plus the airline's lounges at the
            // airports those aircraft fly from (plan §9.7, capped).
            if let target = Self.comfortTarget(of: airlineID, state: state, catalog: context.catalog) {
                Reputation.drift(&airline.reputation.comfort,
                                 toward: target, rate: tuning.driftRate)
            }

            // Value perception: quality delivered relative to the price
            // position travellers actually met. Only routes with an aircraft
            // sell a seat, and each counts by the passengers it carried this
            // month and last — a plain mean over every route let one empty
            // route at a token fare lift the whole airline's value. Before
            // anything has flown, the operating routes count equally.
            let routes = state.operatingRoutes(of: airlineID)
            if !routes.isEmpty {
                var ratioSum = 0.0
                var weightedSum = 0.0
                var passengerSum = 0.0
                for route in routes {
                    let reference = DemandSystem.referenceFare(
                        distanceKm: route.distanceKm, tuning: context.catalog.tuning.demand)
                    // The fare today's travellers booked at: a fare raised
                    // after the morning's bookings is met from tomorrow.
                    let ratio = route.bookedFare.asDouble / reference
                    let passengers = Double(route.economicsThisMonth.passengers
                        + route.economicsLastMonth.passengers)
                    ratioSum += ratio
                    weightedSum += ratio * passengers
                    passengerSum += passengers
                }
                let todayPosition = passengerSum > 0
                    ? weightedSum / passengerSum
                    : ratioSum / Double(routes.count)
                // Unclamped: a fare position is a ratio and routinely
                // exceeds 1 (the generic drift clamps to 0...1, which would
                // silently pin premium pricing at neutral — caught by test).
                airline.reputation.farePositionEWMA +=
                    tuning.valueDriftRate * (todayPosition - airline.reputation.farePositionEWMA)
            }
            let quality = (airline.reputation.punctuality + airline.reputation.reliability
                + airline.reputation.service + airline.reputation.comfort) / 4
            // Neutral quality at reference fare reads 0.5; better quality
            // raises value, premium fares demand premium quality to keep it.
            let valueTarget = min(1, max(0, 0.5 + (quality - 0.5)
                - 0.75 * (airline.reputation.farePositionEWMA - 1)))
            Reputation.drift(&airline.reputation.valuePerception,
                             toward: valueTarget, rate: tuning.valueDriftRate)

            state.airlines[airlineID] = airline
        }
    }
}

extension ReputationSystem {
    /// The service component a tier drifts toward, including the player's
    /// ground-experience capability bump. One definition for the daily system,
    /// the aircraft experience profile and the service-policy preview, so a
    /// forecast cannot promise a different target than the engine delivers.
    /// What the ground-experience capability adds to the player's service
    /// target, before the clamp at 1. Public so copy quotes it (MGMT-19).
    public static let groundExperienceBonus = 0.08

    public static func serviceTarget(for tier: ServiceTier, isPlayer: Bool,
                                     hasGroundExperience: Bool,
                                     tuning: ReputationTuning) -> Double {
        var target = tuning.serviceTarget(tier)
        if isPlayer, hasGroundExperience {
            target = min(1, target + groundExperienceBonus)
        }
        return target
    }

    /// The aircraft comfort reputation is measured on: delivered and
    /// assigned to a route. One parked premium airframe used to lift the
    /// whole airline's comfort, and an order counted before it existed,
    /// though no passenger sits in either.
    public static func comfortFleet(of airline: AirlineID, state: GameState) -> [Aircraft] {
        state.fleet(of: airline).filter { !$0.status.isOnOrder && $0.assignedRoute != nil }
    }

    /// The value the comfort component drifts toward: seat-weighted cabin
    /// comfort plus the lounge lift, clamped at 1. Nil when nothing in the
    /// fleet can be measured. One definition for the daily drift and the
    /// Passenger Experience screen (`FleetComfortSnapshot`).
    public static func comfortTarget(of airline: AirlineID, state: GameState,
                                     catalog: ContentCatalog) -> Double? {
        let fleet = comfortFleet(of: airline, state: state)
        guard let cabins = seatWeightedComfort(of: fleet, catalog: catalog) else { return nil }
        let lounges = state.airlines[airline].map {
            loungeComfortBonus(of: fleet, owner: $0, state: state, catalog: catalog)
        } ?? 0
        return min(1, cabins + lounges)
    }

    /// What lounges add to the comfort target (plan §9.7): each measured
    /// aircraft counts the lounge comfort its route meets at its two ends
    /// (`Airline.loungeComfort`, the demand term's own figure), weighted by
    /// its seats like the cabins, and the sum stops at
    /// `loungeComfortReputationCap`. A lounge lifts comfort only for the
    /// passengers who pass through it, so one flagship lounge at a station
    /// the network barely touches is worth little here.
    public static func loungeComfortBonus(of fleet: [Aircraft], owner: Airline, state: GameState,
                                          catalog: ContentCatalog) -> Double {
        let tuning = catalog.tuning.airportServices
        var seatSum = 0.0
        var weighted = 0.0
        for aircraft in fleet {
            guard let spec = catalog.aircraftType(aircraft.typeCode) else { continue }
            let seats = Double(aircraft.cabin(for: spec).totalSeats)
            seatSum += seats
            if let routeID = aircraft.assignedRoute, let route = state.routes[routeID] {
                weighted += seats * owner.loungeComfort(on: route, tuning: tuning)
            }
        }
        guard seatSum > 0 else { return 0 }
        return min(tuning.loungeComfortReputationCap, weighted / seatSum)
    }

    /// Seat-weighted cabin comfort — the cabin part of `comfortTarget` when
    /// given `comfortFleet`, and nil when nothing in the
    /// fleet can be measured (no aircraft, or no catalog type for any of them).
    public static func seatWeightedComfort(of fleet: [Aircraft],
                                           catalog: ContentCatalog) -> Double? {
        var seatSum = 0.0
        var weighted = 0.0
        for aircraft in fleet {
            guard let spec = catalog.aircraftType(aircraft.typeCode) else { continue }
            let seats = Double(aircraft.cabin(for: spec).totalSeats)
            seatSum += seats
            weighted += seats * aircraft.passengerComfort(
                for: spec, tuning: catalog.tuning.cabin)
        }
        guard seatSum > 0 else { return nil }
        return weighted / seatSum
    }
}
