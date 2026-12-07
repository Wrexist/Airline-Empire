import Foundation

/// How many of the flights a schedule asks for actually fly (TD-035).
///
/// `CompetitorAISystem.airframeDayValue` used to price `rotations × 2`
/// flights a day. The ledger flies fewer, for three reasons the engine
/// itself produces, and this models all three with the engine's own
/// constants — no new tuning:
///
/// 1. **Disruptions.** Each departure is disrupted with probability
///    `1 − currentReliability` (`FlightOpsSystem`): a fifth are cancelled,
///    the rest delayed 45–240 minutes and rolled again. A cancelled leg
///    leaves the airframe at the wrong end, so the return leg expires too.
/// 2. **Tick drift.** Rotations are planned back to back in exact minutes,
///    but a leg boards on the tick its airframe frees up and leaves a tick
///    later, and arrivals and turnarounds round up to whole ticks. Each leg
///    of a packed day starts later than the one before, and once a leg is
///    `scheduledFlightExpiryMinutes` late it expires — with its return leg.
///    This, not disruption, is why five-rotation days complete about 80%
///    (docs/RIVAL_ESTIMATOR_2026-12.md §2).
/// 3. **Checks.** An airframe flying `b` block hours a day wears out in
///    `(1 − threshold) / conditionPerDay(b)` days and then stands for
///    `maintenanceCheckDays` — one more when the day's last leg is still
///    turning round at midnight, because `FleetSystem` will not start a
///    check on a working airframe. The busier the schedule, the more days
///    it loses.
///
/// Measured against 91 route-airframe combinations flown for six months
/// through `ae-demand capacity` (at maximum rotations and at two), the
/// model lands within half a point of the ledger in aggregate.
///
/// Pure and deterministic: arithmetic only, no RNG, and every
/// floating-point sum runs in a fixed (sorted) order.
public enum ScheduleRealisation {
    /// Disruption branches lighter than this are dropped: a third delay of
    /// one leg is about a 1-in-70,000 event and moves no estimate.
    static let negligibleProbability = 1e-7

    /// What a schedule of `rotationsPerDay` round trips on a route of
    /// `distanceKm` is expected to fly: flights on a day the airframes fly,
    /// and the share of days they fly rather than stand in a check.
    /// Their product is the flights a calendar day books; they are kept
    /// apart because a day in the hangar carries nobody, so a passenger
    /// cap applies per flying day, not to the average.
    public struct Operation: Equatable, Sendable {
        public let flightsPerFlyingDay: Double
        public let availability: Double
        public var flightsPerDay: Double { flightsPerFlyingDay * availability }

        public init(flightsPerFlyingDay: Double, availability: Double) {
            self.flightsPerFlyingDay = flightsPerFlyingDay
            self.availability = availability
        }
    }

    /// The expected operation — see `Operation`.
    ///
    /// Rotations beyond one airframe's day are spread over as many
    /// airframes as the scheduler would need, round robin as it assigns
    /// them, each flown in its own day. Assumes the standard operating
    /// window and the type's own turnaround, as
    /// `FlightSchedulingSystem.roundTripsPerAircraftPerDay` does by default.
    public static func expectedOperation(distanceKm: Int, spec: AircraftTypeSpec,
                                         rotationsPerDay: Int, ops: OpsTuning,
                                         fleet: FleetTuning, ageYears: Double = 0,
                                         tickMinutes: Int64 = ScenarioBootstrap.standardTickMinutes)
        -> Operation {
        let none = Operation(flightsPerFlyingDay: 0, availability: 1)
        guard rotationsPerDay > 0 else { return none }
        let perAirframe = FlightSchedulingSystem.roundTripsPerAircraftPerDay(
            distanceKm: distanceKm, spec: spec, ops: ops)
        guard perAirframe > 0 else { return none }
        let airframes = (rotationsPerDay + perAirframe - 1) / perAirframe
        var flying = 0.0, booked = 0.0
        for index in 0..<airframes {
            // The scheduler's round robin: the first `remainder` airframes
            // take one trip more.
            let trips = rotationsPerDay / airframes + (index < rotationsPerDay % airframes ? 1 : 0)
            let one = airframeOperation(distanceKm: distanceKm, spec: spec, rotations: trips,
                                        ops: ops, fleet: fleet, ageYears: ageYears,
                                        tickMinutes: tickMinutes)
            flying += one.flightsPerFlyingDay
            booked += one.flightsPerDay
        }
        return Operation(flightsPerFlyingDay: flying,
                         availability: flying > 0 ? booked / flying : 1)
    }

    /// Completed flights over scheduled ones (1 = every flight flies).
    public static func completionRate(distanceKm: Int, spec: AircraftTypeSpec,
                                      rotationsPerDay: Int, ops: OpsTuning,
                                      fleet: FleetTuning, ageYears: Double = 0) -> Double {
        guard rotationsPerDay > 0 else { return 0 }
        return expectedOperation(distanceKm: distanceKm, spec: spec,
                                 rotationsPerDay: rotationsPerDay, ops: ops,
                                 fleet: fleet, ageYears: ageYears).flightsPerDay
            / Double(rotationsPerDay * 2)
    }

    /// One airframe, one day's rotations.
    static func airframeOperation(distanceKm: Int, spec: AircraftTypeSpec, rotations: Int,
                                  ops: OpsTuning, fleet: FleetTuning, ageYears: Double,
                                  tickMinutes: Int64) -> Operation {
        let flightMinutes = FlightSchedulingSystem.flightMinutes(
            distanceKm: distanceKm, cruiseSpeedKmh: spec.cruiseSpeedKmh,
            overheadMinutes: ops.flightOverheadMinutes)
        // Reliability over the cycle: condition runs from 1 down to the
        // check threshold, so the cycle's mean condition is their midpoint.
        let meanCondition = (1 + fleet.maintenanceConditionThreshold) / 2
        let reliability = max(fleet.reliabilityFloor,
                              spec.reliabilityBaseline
                                - (1 - meanCondition) * fleet.reliabilityConditionWeight
                                - ageYears * fleet.reliabilityAgePenaltyPerYear)
        let day = flyingDay(flightMinutes: flightMinutes,
                            turnaroundMinutes: Int64(spec.turnaroundMinutes),
                            rotations: rotations, disruption: min(0.95, 1 - reliability),
                            ops: ops, tickMinutes: tickMinutes)
        let blockHours = day.flights * Double(flightMinutes) / 60
        let wear = FleetEconomics.conditionPerDay(blockHoursPerDay: blockHours,
                                                  fleet: fleet, ops: ops)
        guard wear > 0 else { return Operation(flightsPerFlyingDay: day.flights, availability: 1) }
        let flyingDays = (1 - fleet.maintenanceConditionThreshold) / wear
        let standingDays = Double(fleet.maintenanceCheckDays) + day.busyAtMidnight
        return Operation(flightsPerFlyingDay: day.flights,
                         availability: flyingDays / (flyingDays + standingDays))
    }

    /// Where an airframe is between legs: the tick it is free from, and
    /// which end it stands at. Ordered so the walk below is deterministic.
    private struct Position: Hashable, Comparable {
        let freeAt: Int64
        let atOrigin: Bool
        static func < (a: Position, b: Position) -> Bool {
            (a.freeAt, a.atOrigin ? 0 : 1) < (b.freeAt, b.atOrigin ? 0 : 1)
        }
    }

    /// A departure still to be attempted: when it is due, and the earliest
    /// tick it can be attempted (the tick after it boarded or was delayed).
    private struct Attempt: Hashable, Comparable {
        let due: Int64
        let notBefore: Int64
        static func < (a: Attempt, b: Attempt) -> Bool {
            (a.due, a.notBefore) < (b.due, b.notBefore)
        }
    }

    /// The expected flights one airframe completes on a flying day, and the
    /// probability that it is still working its last leg at midnight.
    ///
    /// A walk of the day `FlightSchedulingSystem` plans and
    /// `FlightOpsSystem` flies, carrying a probability for every distinct
    /// position the airframe can be in between legs:
    ///
    /// - a leg boards on the first tick at or after `departure − boarding`
    ///   that its airframe is free and at its end, unless it is already
    ///   `scheduledFlightExpiryMinutes` late — then it expires;
    /// - it departs on the first later tick at or after its departure time,
    ///   where a disruption cancels it (freeing the airframe where it
    ///   stands) or delays it and the attempt repeats;
    /// - it arrives on the first tick after its block time, and frees the
    ///   airframe on the first tick after the turnaround.
    static func flyingDay(flightMinutes: Int64, turnaroundMinutes: Int64, rotations: Int,
                          disruption: Double, ops: OpsTuning,
                          tickMinutes: Int64) -> (flights: Double, busyAtMidnight: Double) {
        guard rotations > 0, tickMinutes > 0 else { return (0, 0) }
        // Remembered: the walk costs about a millisecond, and the map's
        // recommendations price every candidate airframe on every rebuild.
        // A pure function of its key, so a hit is bit-for-bit what a
        // recomputation would give and determinism is unaffected.
        let key = DayKey(flightMinutes: flightMinutes, turnaroundMinutes: turnaroundMinutes,
                         rotations: rotations, disruptionBits: disruption.bitPattern,
                         tickMinutes: tickMinutes,
                         startMinute: ops.operatingDayStartMinute,
                         boardingMinutes: ops.boardingMinutes,
                         expiryMinutes: ops.scheduledFlightExpiryMinutes,
                         delayMin: ops.delayMinutesMin, delayMax: ops.delayMinutesMax,
                         cancellationBits: ops.cancellationShareOfDisruptions.bitPattern)
        if let known = DayCache.shared.value(for: key) { return known }
        let day = walkDay(flightMinutes: flightMinutes, turnaroundMinutes: turnaroundMinutes,
                          rotations: rotations, disruption: disruption, ops: ops,
                          tickMinutes: tickMinutes)
        DayCache.shared.store(day, for: key)
        return day
    }

    private static func walkDay(flightMinutes: Int64, turnaroundMinutes: Int64, rotations: Int,
                                disruption: Double, ops: OpsTuning,
                                tickMinutes: Int64) -> (flights: Double, busyAtMidnight: Double) {
        func tickAtOrAfter(_ minute: Int64) -> Int64 {
            let remainder = minute % tickMinutes
            return remainder == 0 ? minute : minute + tickMinutes - remainder
        }
        let roundTrip = 2 * (flightMinutes + turnaroundMinutes)
        let delayChoices = Double(ops.delayMinutesMax - ops.delayMinutesMin + 1)
        let cancelled = disruption * ops.cancellationShareOfDisruptions
        let delayedEach = disruption * (1 - ops.cancellationShareOfDisruptions) / delayChoices

        var positions: [Position: Double] = [Position(freeAt: 0, atOrigin: true): 1]
        var flown = 0.0
        for leg in 0..<(rotations * 2) {
            let outbound = leg % 2 == 0
            let departure = ops.operatingDayStartMinute + Int64(leg / 2) * roundTrip
                + (outbound ? 0 : flightMinutes + turnaroundMinutes)
            var next: [Position: Double] = [:]
            for position in positions.keys.sorted() {
                let mass = positions[position]!
                // At the other end (a cancelled leg left it there): this leg
                // never boards and expires; the airframe stays put.
                guard position.atOrigin == outbound else {
                    next[position, default: 0] += mass; continue
                }
                let boards = max(tickAtOrAfter(departure - ops.boardingMinutes), position.freeAt)
                guard boards < departure + ops.scheduledFlightExpiryMinutes else {
                    next[position, default: 0] += mass; continue
                }
                var attempts: [Attempt: Double] = [Attempt(due: departure, notBefore: boards): mass]
                while let attempt = attempts.keys.min() {
                    let weight = attempts.removeValue(forKey: attempt)!
                    guard weight >= negligibleProbability else { continue }
                    let departs = max(attempt.notBefore + tickMinutes, tickAtOrAfter(attempt.due))
                    if disruption > 0 {
                        next[Position(freeAt: departs, atOrigin: outbound), default: 0]
                            += weight * cancelled
                        // Re-attempted on the tick the new time falls in,
                        // carried at that tick so equal outcomes merge. The
                        // delay is added to the departure TIME, not to now,
                        // so a leg that boarded late can absorb it; when it
                        // cannot, when it boarded no longer matters.
                        var low = attempt.due + Int64(ops.delayMinutesMin)
                        let high = attempt.due + Int64(ops.delayMinutesMax)
                        while low <= high {
                            let due = tickAtOrAfter(low)
                            let top = min(due, high)
                            let key = Attempt(due: due,
                                              notBefore: due >= departs + tickMinutes ? 0 : departs)
                            attempts[key, default: 0] += weight * delayedEach * Double(top - low + 1)
                            low = top + 1
                        }
                    }
                    let completed = weight * (1 - disruption)
                    flown += completed
                    let arrives = tickAtOrAfter(departs + flightMinutes)
                    let frees = tickAtOrAfter(arrives + turnaroundMinutes)
                    next[Position(freeAt: frees, atOrigin: !outbound), default: 0] += completed
                }
            }
            positions = next
        }
        let midnight = GameCalendar.minutesPerDay
        let busy = positions.keys.sorted().reduce(0.0) {
            $0 + ($1.freeAt > midnight ? positions[$1]! : 0)
        }
        return (flown, busy)
    }
}

/// Everything a flying day's walk depends on.
private struct DayKey: Hashable {
    let flightMinutes: Int64
    let turnaroundMinutes: Int64
    let rotations: Int
    let disruptionBits: UInt64
    let tickMinutes: Int64
    let startMinute: Int64
    let boardingMinutes: Int64
    let expiryMinutes: Int64
    let delayMin: Int
    let delayMax: Int
    let cancellationBits: UInt64
}

/// The walk's memo, shared by every caller on every thread. Bounded: the
/// keys are route lengths × airframe types × rotations, a few thousand in
/// the whole world, and the table is simply emptied if it ever fills.
private final class DayCache: @unchecked Sendable {
    static let shared = DayCache()
    private static let capacity = 8_192
    private let lock = NSLock()
    private var table: [DayKey: (flights: Double, busyAtMidnight: Double)] = [:]

    func value(for key: DayKey) -> (flights: Double, busyAtMidnight: Double)? {
        lock.lock(); defer { lock.unlock() }
        return table[key]
    }

    func store(_ value: (flights: Double, busyAtMidnight: Double), for key: DayKey) {
        lock.lock(); defer { lock.unlock() }
        if table.count >= Self.capacity { table.removeAll(keepingCapacity: true) }
        table[key] = value
    }
}
