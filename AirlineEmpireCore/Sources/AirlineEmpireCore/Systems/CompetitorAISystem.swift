/// AI airline decision-making (docs/AI.md). Each AI gets one decision slot
/// per `decisionIntervalDays`, staggered by airline ID so the market moves
/// continuously rather than in lockstep. All actions are ordinary commands
/// run through their own validators — a rejected decision simply doesn't
/// happen, exactly as for the player.
public struct CompetitorAISystem: SimulationSystem {
    public let id = "competitorAI"
    public let cadence = Cadence.daily
    /// What this pipeline's rivals rank candidate markets by. The shipped
    /// game runs `shippedRankingBasis`; the scan and probe executables build
    /// a pipeline on `.profit` to re-measure the alternative.
    public let rankingBasis: RankingBasis

    public init(rankingBasis: RankingBasis = CompetitorAISystem.shippedRankingBasis) {
        self.rankingBasis = rankingBasis
    }

    public func update(state: inout GameState, context: SimContext) {
        let tuning = context.catalog.tuning.ai
        for airlineID in state.orderedAirlineIDs {
            guard let airline = state.airlines[airlineID],
                  airline.kind == .ai, airline.status == .active,
                  let profile = airline.aiProfile else { continue }
            guard (state.clock.now.dayIndex + airlineID.raw)
                    % Int64(tuning.decisionIntervalDays) == 0 else {
                retryRefusedClosures(airlineID, profile: profile, state: &state,
                                     context: context, tuning: tuning)
                continue
            }
            decide(airlineID: airlineID, profile: profile,
                   state: &state, context: context, tuning: tuning)
        }
    }

    // MARK: Tuning constants (rival behaviour, not content)

    /// Largest step a fare takes back toward the archetype's own fare in one
    /// decision: about a month from the deepest cut (0.6 of reference) to
    /// the low-cost fare, so a recovery reads as a recovery, not a jump.
    static let fareRecoveryStep = 0.10
    /// A fare already within this of where it would recover to is left
    /// alone, so pricing does not chase cents.
    static let fareRecoveryDeadband = 0.02
    /// Seats a route must have put on sale over the last and current month
    /// before its recent load factor is trusted over its lifetime one.
    static let minimumRecentSeats: Int64 = 500

    // MARK: Decision procedure (priority-ordered)

    private func decide(airlineID: AirlineID, profile: AIProfile,
                        state: inout GameState, context: SimContext, tuning: AITuning) {
        let (runway, monthlyCosts) = cashRunway(airlineID, state: state, context: context)

        // 1. Survival: low reserves alone are not a reason to liquidate a
        // cash-generating network. Include principal repayments, but exclude
        // aircraft sales and loan proceeds from recurring cash generation.
        if isDistressed(airlineID, runway: runway, state: state, tuning: tuning) {
            retrench(airlineID, state: &state, context: context)
            return
        }

        // 2. Put idle aircraft to work. A slot that placed an airframe is
        // spent; one that could not — no market in range worth opening —
        // goes on to the network, or an unplaceable airframe would freeze
        // the airline's pricing for good (AE-040, BUG-053: SwiftJet's
        // fourth turboprop at Osaka had nowhere to go, and the airline
        // never answered an undercut on Tokyo–Osaka).
        //
        // An airframe with nowhere to go at all — no hot route it can serve
        // and no market worth opening from where it stands — is handed back
        // or sold, as `retrench` would. Only retrench used to shed idle
        // metal, and a profitable airline never retrenches: the audit
        // watched TerraLink keep a leased regional jet idle at Jakarta for
        // three years at $315k a month, and that one airframe also froze
        // every further acquisition (growth waits for a fully placed fleet).
        if let idle = state.fleet(of: airlineID).first(where: {
            $0.isOperational && $0.assignedRoute == nil && $0.activeFlight == nil
        }) {
            switch employ(idle, airlineID: airlineID, profile: profile,
                          state: &state, context: context, tuning: tuning) {
            case .employed:
                return
            case .nowhereToGo:
                shed(idle, airlineID: airlineID, state: &state, context: context)
            case .refused:
                break
            }
        }

        // Whether another airframe can come this decision: the request a
        // route makes by flying one trip above its capacity is only worth
        // its slots while it can be answered.
        let latestNet = state.finance.byAirline[airlineID]?.latest?.netProfit ?? .zero
        let canGrow = runway >= profile.expandRunwayMonths && latestNet >= .zero
            && state.fleet(of: airlineID).count < tuning.maxFleetPerAirline

        // 3. Tune the network: pricing responses and frequency.
        manageRoutes(airlineID, profile: profile, canAnswerRequests: canGrow,
                     state: &state, context: context, tuning: tuning)

        // 4. Grow when healthy — and only by an outlay that leaves the
        // airline above its own retrench line. AE-041 measured the
        // conservative archetype buying a used airframe on a six-month
        // runway, landing on one month, and retrenching a week later:
        // closing the full, earning route it had just opened and selling
        // the airframe it had just bought, in 143 of 150 campaigns
        // (BUG-054, docs/AE041_ECONOMIC_CREDIBILITY.md §3).
        if canGrow,
           // Cash reserves alone do not make another aircraft productive.
           // Keep managing routes above, but place existing aircraft and
           // cover operating/financing costs before adding more obligations.
           state.fleet(of: airlineID).allSatisfy({ $0.assignedRoute != nil }) {
            acquireAircraft(airlineID, profile: profile, state: &state,
                            context: context, tuning: tuning,
                            cashFloor: Money(rounding: monthlyCosts * profile.expandRunwayMonths))
        }
    }

    /// Short of cash and not generating any: the retrench line.
    private func isDistressed(_ airlineID: AirlineID, runway: Double,
                              state: GameState, tuning: AITuning) -> Bool {
        let latest = state.finance.byAirline[airlineID]?.latest
        let recurringCash = latest.map { $0.netProfit + $0.total(.loanPrincipal) }
        return runway < tuning.retrenchRunwayMonths
            && (state.ledger.balance(of: airlineID) < .zero
                || (recurringCash.map { $0 < .zero } ?? true))
    }

    // MARK: Health

    private func cashRunwayMonths(_ airlineID: AirlineID, state: GameState,
                                  context: SimContext) -> Double {
        cashRunway(airlineID, state: state, context: context).months
    }

    /// Months of cash at the airline's monthly costs, and those costs.
    private func cashRunway(_ airlineID: AirlineID, state: GameState,
                            context: SimContext) -> (months: Double, monthlyCosts: Double) {
        let balance = state.ledger.balance(of: airlineID).asDouble
        let costs: Double
        if let statement = state.finance.byAirline[airlineID]?.latest {
            costs = max(1, -statement.operatingExpenses.asDouble
                - statement.financingCost.asDouble)
        } else {
            // Pre-statement estimate: overhead + payroll + lease burden.
            let finance = context.catalog.tuning.finance
            var estimate = finance.overheadBaseMonthly.asDouble
            for aircraft in state.fleet(of: airlineID) {
                estimate += finance.payrollPerAircraftMonthly.asDouble
                if case .leased(let rate, _) = aircraft.ownership {
                    estimate += rate.asDouble
                }
            }
            costs = max(1, estimate)
        }
        return (balance / costs, costs)
    }

    private func retrench(_ airlineID: AirlineID, state: inout GameState,
                          context: SimContext) {
        if let worst = worstLossMaker(airlineID, state: state) {
            closeRoute(worst, airlineID: airlineID, state: &state, context: context)
        }
        // Shed idle metal: return leases, sell owned.
        for aircraft in state.fleet(of: airlineID)
        where aircraft.assignedRoute == nil && aircraft.isOperational
            && aircraft.activeFlight == nil {
            shed(aircraft, airlineID: airlineID, state: &state, context: context)
        }
    }

    /// The biggest loss-maker (closed month figures) — among the routes
    /// that flew a closed month. A route opened in the last days of a month
    /// has a closed month of costs and no revenue, and read as the worst
    /// loss-maker while it was flying full (BUG-054). Nil when none lost.
    private func worstLossMaker(_ airlineID: AirlineID, state: GameState) -> Route? {
        let routes = state.routes(of: airlineID).filter { $0.economicsLastMonth.revenueCents > 0 }
        guard let worst = routes.min(by: {
            $0.economicsLastMonth.directOperatingProfit < $1.economicsLastMonth.directOperatingProfit
        }), worst.economicsLastMonth.directOperatingProfit < .zero else { return nil }
        return worst
    }

    /// Returns a lease or sells an owned airframe.
    private func shed(_ aircraft: Aircraft, airlineID: AirlineID,
                      state: inout GameState, context: SimContext) {
        if aircraft.ownership.isLeased {
            issue(ReturnLeasedAircraftCommand(lessee: airlineID, aircraftID: aircraft.id),
                  state: &state, context: context)
        } else {
            issue(SellAircraftCommand(seller: airlineID, aircraftID: aircraft.id),
                  state: &state, context: context)
        }
    }

    /// Closes a route the AI has decided to leave. The AI decides at
    /// midnight, and full days of rotations run past it
    /// (`FlightSchedulingSystem`), so a busy route can still have a flight
    /// in the air and the close is refused. It used to be retried only at
    /// the next weekly decision, flying a loss-maker at full frequency in
    /// between; now the route drops to one rotation (always allowed) and
    /// `retryRefusedClosures` tries again the next day.
    @discardableResult
    private func closeRoute(_ route: Route, airlineID: AirlineID,
                            state: inout GameState, context: SimContext) -> Bool {
        if issue(CloseRouteCommand(airline: airlineID, route: route.id),
                 state: &state, context: context) { return true }
        if route.dailyRoundTrips > 1 {
            issue(SetRouteFrequencyCommand(airline: airlineID, route: route.id,
                                           dailyRoundTrips: 1),
                  state: &state, context: context)
        }
        return false
    }

    /// Between decisions: closes a route the AI already tried to close — it
    /// sits at the one rotation `closeRoute` left it at, and the rule that
    /// closed it still holds (the load rule in `manageRoutes`, or the worst
    /// loss-maker of an airline still in distress).
    private func retryRefusedClosures(_ airlineID: AirlineID, profile: AIProfile,
                                      state: inout GameState, context: SimContext,
                                      tuning: AITuning) {
        let candidates = state.routes(of: airlineID).filter {
            $0.dailyRoundTrips == 1 && $0.isOperating
                && $0.economicsLastMonth.directOperatingProfit < .zero
        }
        guard !candidates.isEmpty else { return }
        let distressed = isDistressed(
            airlineID, runway: cashRunwayMonths(airlineID, state: state, context: context),
            state: state, tuning: tuning)
        let worst = distressed ? worstLossMaker(airlineID, state: state)?.id : nil
        for route in candidates {
            let losingOnLoad = route.stats.seatsFlown > 500
                && Self.recentLoadFactor(of: route) < tuning.shrinkLoadFactor
            guard losingOnLoad || route.id == worst else { continue }
            issue(CloseRouteCommand(airline: airlineID, route: route.id),
                  state: &state, context: context)
        }
    }

    // MARK: Network

    /// What a decision slot did with an idle airframe.
    enum EmployOutcome {
        case employed
        /// A place existed, but the command for it was refused.
        case refused
        /// No hot route it can serve and no market worth opening from
        /// where it stands.
        case nowhereToGo
    }

    private func employ(_ aircraft: Aircraft, airlineID: AirlineID, profile: AIProfile,
                        state: inout GameState, context: SimContext,
                        tuning: AITuning) -> EmployOutcome {
        // Prefer thickening an existing route that is running hot — but only
        // one whose assigned aircraft cannot already fly its frequency. A
        // route pinned at full load is hot forever, and a route at the
        // frequency cap absorbed every airframe its airline ever bought:
        // measured over five years, no rival opened a second route and one
        // carried sixteen aircraft on a pair that could use ten
        // (docs/RIVAL_PRESSURE_AUDIT.md §3, BUG-042). The first such route
        // this airframe can actually serve: asking only of the first hot
        // route skipped a second one it could fly and opened a new market
        // instead.
        var placeExisted = false
        if let hot = state.routes(of: airlineID).first(where: {
            isHot($0, tuning: tuning)
                && routeNeedsAnotherAircraft($0, state: state, context: context)
                && routeServableBy(aircraft, route: $0, state: state, context: context)
        }) {
            placeExisted = true
            if issue(AssignAircraftToRouteCommand(airline: airlineID, route: hot.id,
                                                  aircraftID: aircraft.id),
                     state: &state, context: context) { return .employed }
        }
        // Otherwise open the best new market from an airport we sit at.
        guard let spec = context.catalog.aircraftType(aircraft.typeCode) else { return .refused }
        let airline = state.airlines[airlineID]!
        guard let candidate = bestMarket(from: aircraft.location, airline: airline,
                                         spec: spec, profile: profile,
                                         state: state, context: context, tuning: tuning)
        else { return placeExisted ? .refused : .nowhereToGo }
        let reference = DemandSystem.referenceFare(
            distanceKm: candidate.distanceKm, tuning: context.catalog.tuning.demand)
        let fare = Money(rounding: reference * profile.priceFactor)
        if issue(OpenRouteCommand(airline: airlineID, origin: aircraft.location,
                                  destination: candidate.destination,
                                  dailyRoundTrips: tuning.initialRoundTrips,
                                  ticketPrice: fare),
                 state: &state, context: context) {
            if let route = state.routes.values.first(where: {
                $0.airline == airlineID
                    && $0.sameMarket(origin: aircraft.location,
                                     destination: candidate.destination)
            }) {
                issue(AssignAircraftToRouteCommand(airline: airlineID, route: route.id,
                                                   aircraftID: aircraft.id),
                      state: &state, context: context)
            }
            return .employed
        }
        return .refused
    }

    /// A route running full enough to want more: on its recent load factor
    /// (`recentLoadFactor`), with some flying behind it.
    private func isHot(_ route: Route, tuning: AITuning) -> Bool {
        route.stats.seatsFlown > 0
            && Self.recentLoadFactor(of: route) > tuning.expandLoadFactor
    }

    /// The load factor the AI steers frequency and aircraft by: the last
    /// closed month and the month so far together, once they have put
    /// `minimumRecentSeats` on sale; the lifetime figure before that (a new
    /// route, or a save from before monthly seats were tracked).
    ///
    /// It used to be the lifetime figure alone, which on a mature route
    /// barely moves: measured over five years, a pair whose last quarter
    /// ran at 0.67 still read 0.92 and kept gaining rotations, one whose
    /// last quarter ran at 0.95 read 0.80 and gained nothing, and the
    /// shrink-and-close rule could never fire on a route that was once
    /// healthy.
    static func recentLoadFactor(of route: Route) -> Double {
        let seats = route.economicsLastMonth.seatsFlown + route.economicsThisMonth.seatsFlown
        guard seats >= minimumRecentSeats else { return route.stats.loadFactor }
        let passengers = route.economicsLastMonth.passengers
            + route.economicsThisMonth.passengers
        return Double(passengers) / Double(seats)
    }

    /// One airport considered from where an airframe sits: scored, or the
    /// reason it was not.
    public struct MarketCandidate: Equatable, Sendable {
        public enum Verdict: Equatable, Sendable {
            case scored(Double)
            case regionExcluded
            case ineligible
            case alreadyServed
            case noSlots
            /// Too few passengers for an entrant (`minViableDailyDemand`).
            case belowFloor(Double)
            /// Enough passengers, but one airframe is worth nothing on it
            /// (on the profit basis: would lose money).
            case unprofitable(Double)
        }
        public let destination: AirportCode
        public let distanceKm: Int
        /// Position in the distance-ordered list from the origin, from 1.
        public let nearestRank: Int
        public let verdict: Verdict

        public var score: Double? {
            if case .scored(let value) = verdict { return value }
            return nil
        }
    }

    /// The airports an airline would consider from `origin` — the horizon —
    /// in the order the AI walks them.
    ///
    /// The sixteen nearest airports by great-circle distance
    /// (`candidateMarketLimit`), as built. AE-039 measured whether the
    /// world needed more: at 24, 48 and all 93 the rivals reached exactly
    /// the same player pairs as at 16, because the ranking, not the list,
    /// decided (docs/HORIZON_AUDIT.md §3). The horizon stays.
    public static func horizon(from origin: AirportCode, catalog: ContentCatalog,
                               tuning: AITuning) -> [(AirportSpec, Int)] {
        catalog.nearestAirports(to: origin, limit: tuning.candidateMarketLimit)
    }

    /// Every candidate in the horizon from `origin`, with its verdict — the
    /// AI's own evaluation, exposed so a diagnostic or a test can ask why a
    /// market was or was not chosen without a second implementation.
    /// `limit` overrides the horizon size (a diagnostic asks for the whole
    /// world to see what lies beyond).
    public static func candidateMarkets(from origin: AirportCode, airline: Airline,
                                        spec: AircraftTypeSpec, profile: AIProfile,
                                        state: GameState, catalog: ContentCatalog,
                                        tuning: AITuning,
                                        limit: Int? = nil,
                                        basis: RankingBasis = shippedRankingBasis) -> [MarketCandidate] {
        guard let originSpec = catalog.airport(origin) else { return [] }
        // The offer this airline would put on a new pair: a starter
        // operation at its archetype's fare, carrying its own reputation.
        let entrantQuality = DemandSystem.representativeStarterQuality(
            tuning: catalog.tuning.demand)
            * airline.reputation.demandMultiplier(tuning: catalog.tuning.reputation)
        let considered = limit.map { catalog.nearestAirports(to: origin, limit: $0) }
            ?? horizon(from: origin, catalog: catalog, tuning: tuning)
        var out: [MarketCandidate] = []
        out.reserveCapacity(considered.count)
        for (rank, (destinationSpec, distance)) in considered.enumerated() {
            let destination = destinationSpec.code
            func candidate(_ verdict: MarketCandidate.Verdict) -> MarketCandidate {
                MarketCandidate(destination: destination, distanceKm: distance,
                                nearestRank: rank + 1, verdict: verdict)
            }
            if profile.homeRegionOnly && destinationSpec.region != originSpec.region {
                out.append(candidate(.regionExcluded)); continue
            }
            guard catalog.routeEligibility(from: origin, to: destination,
                                           aircraftRangeKm: spec.rangeKm,
                                           aircraftRunwayRequirement: spec.runwayRequirement)
                .isEmpty else { out.append(candidate(.ineligible)); continue }
            // Already served by us?
            if state.routes.values.contains(where: {
                $0.airline == airline.id
                    && $0.sameMarket(origin: origin, destination: destination)
            }) { out.append(candidate(.alreadyServed)); continue }
            // Slots for the initial frequency at both ends?
            // The shared pool as the route command reads it: a player's pier
            // holds its own slots outside it.
            let movements = Route.dailySlotMovements(roundTrips: tuning.initialRoundTrips)
            if movements > state.slotsAvailable(to: airline.id, at: origin, catalog: catalog)
                || movements > state.slotsAvailable(to: airline.id, at: destination, catalog: catalog) {
                out.append(candidate(.noSlots)); continue
            }

            let pool = DemandSystem.demandPool(from: origin, to: destination,
                                               date: state.currentDate,
                                               economicIndex: state.world.economicIndex,
                                               catalog: catalog)
            // In route-id order, not dictionary order: these are summed
            // into a floating-point utility (`DemandSystem.incumbentUtilities`)
            // and floating-point addition is not associative, so an
            // unordered iteration could hand two runs of the same world
            // different last bits. The project's convention for exactly
            // this reason is `orderedRouteIDs` (`GameState.swift:51`).
            let incumbents = state.orderedRouteIDs.compactMap { state.routes[$0] }
                .filter { $0.sameMarket(origin: origin, destination: destination) }
            let passengers = DemandSystem.poolAvailableToEntrant(
                pool: pool, fareRatio: profile.priceFactor, quality: entrantQuality,
                incumbents: incumbents, state: state, catalog: catalog)
            guard passengers >= tuning.minViableDailyDemand else {
                out.append(candidate(.belowFloor(passengers))); continue
            }
            // The floor above asks whether the market is big enough to be
            // worth entering (`poolAvailableToEntrant`, in pool units, as
            // calibrated). The score asks what this airframe would earn on
            // it, and since AE-044 that question is answered by the demand
            // engine's own allocation for this airframe at this frequency
            // rather than by the pool figure (TD-033).
            //
            // Priced at the frequency this airframe would settle at
            // (TD-036), not at its maximum. The maximum described a day a
            // thin market never reaches — the load rule stops adding trips
            // once the seats outrun the passengers — and so over-priced
            // exactly the markets that disappoint. Pricing the opening two
            // trips outright was measured too: it re-ranked every market
            // toward long pairs and removed the only rival entries into the
            // player's markets (docs/RIVAL_ESTIMATOR_2026-12.md §4).
            let reputation = airline.reputation.demandMultiplier(tuning: catalog.tuning.reputation)
            let settled = settledRotations(
                origin: originSpec, destination: destinationSpec, distanceKm: distance,
                spec: spec, fareRatio: profile.priceFactor,
                reputationMultiplier: reputation, incumbents: incumbents,
                state: state, catalog: catalog, tuning: tuning)
            let score = airframeDayEstimate(
                origin: originSpec, destination: destinationSpec, distanceKm: distance,
                spec: spec, fareRatio: profile.priceFactor,
                serviceTier: airline.serviceTier,
                reputationMultiplier: reputation,
                incumbents: incumbents, rotationsPerDay: settled,
                state: state, catalog: catalog, basis: basis).value
            guard score > 0 else { out.append(candidate(.unprofitable(score))); continue }
            out.append(candidate(.scored(score)))
        }
        return out
    }

    /// The round trips one airframe of `spec` would fly on a market once
    /// `manageRoutes` has had its way: opened at `initialRoundTrips`, then
    /// raised a trip a decision while the load it flies stays above
    /// `expandLoadFactor`, up to what the airframe can rotate. The load is
    /// the demand engine's for that frequency over the seats the flights
    /// that will fly put on sale (`ScheduleRealisation`), which is what
    /// `recentLoadFactor` reads back from the ledger.
    public static func settledRotations(
        origin: AirportSpec, destination: AirportSpec, distanceKm: Int,
        spec: AircraftTypeSpec, fareRatio: Double, reputationMultiplier: Double,
        incumbents: [Route], state: GameState, catalog: ContentCatalog,
        tuning: AITuning) -> Int {
        let maximum = FlightSchedulingSystem.roundTripsPerAircraftPerDay(
            distanceKm: distanceKm, spec: spec, ops: catalog.tuning.ops)
        var rotations = min(tuning.initialRoundTrips, maximum)
        while rotations > 0, rotations < maximum {
            let demand = DemandSystem.serviceDemand(
                origin: origin.code, destination: destination.code, spec: spec,
                roundTripsPerDay: rotations, fareRatio: fareRatio,
                reputationMultiplier: reputationMultiplier, incumbents: incumbents,
                state: state, catalog: catalog)
            let seats = ScheduleRealisation.expectedOperation(
                distanceKm: distanceKm, spec: spec, rotationsPerDay: rotations,
                ops: catalog.tuning.ops, fleet: catalog.tuning.fleet).flightsPerFlyingDay
                * Double(spec.seats)
            guard seats > 0, demand.capturedPerDay / seats > tuning.expandLoadFactor else { break }
            rotations += 1
        }
        return rotations
    }

    /// What a candidate market is ranked by.
    public enum RankingBasis: Sendable {
        /// The revenue one airframe day sells on the market: the passengers
        /// the demand engine leaves an entrant, capped by the airframe's
        /// seats over the flights that will fly at the frequency it would
        /// settle at (`settledRotations`, `ScheduleRealisation`), at the
        /// archetype's fare. Shipped.
        case revenue
        /// The same, less the fuel, fees, crew, maintenance and service the
        /// flight system posts. Measured in AE-039 and not shipped: it
        /// reaches Stockholm, but no market in the world is profitable for
        /// the regional archetype's turboprops at hub fees, so that rival
        /// never flies, and the archetypes that do fly only their best
        /// markets cross the balance battery's margin line
        /// (docs/HORIZON_AUDIT.md §4).
        case profit
    }

    /// The shipped basis (AE-041). A constant: the basis used to be a
    /// mutable global that tooling — and one test — flipped to `.profit` and
    /// back, which raced every other suite running in parallel and could
    /// hand a campaign test the wrong rivals. A different basis is now a
    /// parameter: `CompetitorAISystem(rankingBasis:)`,
    /// `GamePipeline.standard(aiRankingBasis:)`, or `basis:` on the
    /// estimator functions below.
    public static let shippedRankingBasis: RankingBasis = .revenue

    /// What one airframe of `spec` would sell on a market per day, in
    /// dollars — and, on the `.profit` basis, what it would keep after the
    /// fuel, fees, crew, maintenance and service the flight system posts
    /// per flight (`FlightOpsSystem`) — for `rotationsPerDay` round trips
    /// (the scheduler's own maximum when nil), of which only as many as
    /// will actually fly are priced (`ScheduleRealisation`, TD-035).
    ///
    /// AE-039 measured that ranking by passengers alone made every hub
    /// chase its shortest large pairs first — a 370 km pair with 2,000
    /// passengers outranked a 1,400 km pair with 700 forever, though one
    /// airframe fills on either and earns twice the fare on the longer —
    /// so second-tier cities never came up, at any horizon size
    /// (docs/HORIZON_AUDIT.md §3). This is the question `employ` is
    /// actually asking: where does this airframe sell the most?
    public static func airframeDayValue(distanceKm: Int, passengersPerDay: Double,
                                        spec: AircraftTypeSpec, fareRatio: Double,
                                        serviceTier: ServiceTier,
                                        origin: AirportSpec, destination: AirportSpec,
                                        state: GameState, catalog: ContentCatalog,
                                        rotationsPerDay: Int? = nil,
                                        tripsPerDay: Double? = nil,
                                        basis: RankingBasis = shippedRankingBasis) -> Double {
        let ops = catalog.tuning.ops
        let operation: ScheduleRealisation.Operation
        if let tripsPerDay {
            // A long-haul rotation flown less than daily (the player's
            // estimates), as a fraction of a round trip a day. The rivals
            // fly day routes only, and `ScheduleRealisation` walks a day
            // route's day, so the fraction is priced as planned.
            guard tripsPerDay > 0 else { return 0 }
            operation = ScheduleRealisation.Operation(flightsPerFlyingDay: tripsPerDay * 2,
                                                      availability: 1)
        } else {
            let rotations = rotationsPerDay ?? FlightSchedulingSystem.roundTripsPerAircraftPerDay(
                distanceKm: distanceKm, spec: spec, ops: ops)
            guard rotations > 0 else { return 0 }
            // The flights that will fly, not the ones that will be scheduled
            // (TD-035): `rotations × 2` over-read every flight-scaled line and
            // the seat cap by 3% on a loose day and 20% on a packed one, which
            // read as a bias toward small airframes (their shorter turnarounds
            // pack the day tighter). Priced per flying day, then scaled by the
            // days the airframe is not in a check — a day in the hangar
            // carries nobody, so the seat cap applies to a flying day.
            operation = ScheduleRealisation.expectedOperation(
                distanceKm: distanceKm, spec: spec, rotationsPerDay: rotations,
                ops: ops, fleet: catalog.tuning.fleet)
        }
        let flights = operation.flightsPerFlyingDay
        let carried = min(passengersPerDay, flights * Double(spec.seats))
        let fare = DemandSystem.referenceFare(distanceKm: distanceKm,
                                             tuning: catalog.tuning.demand) * fareRatio
        let revenue = carried * fare
        guard basis == .profit else { return revenue * operation.availability }

        let blockHours = Double(FlightSchedulingSystem.flightMinutes(
            distanceKm: distanceKm, cruiseSpeedKmh: spec.cruiseSpeedKmh,
            overheadMinutes: ops.flightOverheadMinutes)) / 60
        let fuel = flights * spec.fuelBurnKgPerKm * Double(distanceKm) / 1000
            * state.world.fuelPricePerTon.asDouble
        // The flight system's own fee arithmetic: movements for this
        // airframe's size, passengers at the arrival end (half land at each).
        let movementFees = flights * (origin.movementFee(for: spec, ops: ops).asDouble
                                      + destination.movementFee(for: spec, ops: ops).asDouble)
        let passengerFees = carried / 2
            * (origin.passengerFee.asDouble + destination.passengerFee.asDouble)
        let crew = flights * blockHours
            * (Double(spec.crewCockpit) * ops.crewCostPerBlockHourCockpit.asDouble
               + Double(spec.crewCabin) * ops.crewCostPerBlockHourCabin.asDouble)
        // Maintenance as the fleet system will book it — checks, not hours
        // (AE-040: the hourly rate here was ten times the ledger).
        let maintenance = FleetEconomics.expectedMaintenancePerDay(
            type: spec, ageYears: 0, blockHoursPerDay: flights * blockHours,
            fleet: catalog.tuning.fleet, ops: ops)
        let service = carried * catalog.tuning.reputation.serviceCostPerPax(serviceTier).asDouble
        return (revenue - fuel - movementFees - passengerFees - crew - maintenance - service)
            * operation.availability
    }

    /// One airframe's value on one market, with the passengers derived from
    /// the demand engine rather than taken as an input.
    ///
    /// This is `airframeDayValue` asked properly. The caller no longer
    /// supplies a passenger figure — which is how the same number came to
    /// be used for a 68-seat turboprop and a 184-seat narrowbody on the
    /// same pair (TD-033) — and the demand is priced for the *same*
    /// service the capacity and the costs are priced for, which is what
    /// makes the two halves of the estimate describe one operation
    /// (docs/AE044_ROOT_CAUSE.md §2).
    public struct AirframeDayEstimate: Equatable, Sendable {
        /// Rotations the estimate is priced at — the scheduler's own
        /// maximum for this airframe on this length unless overridden.
        public let rotationsPerDay: Int
        public let demand: DemandSystem.ServiceDemand
        /// Revenue, or profit on the `.profit` basis, for one airframe day.
        public let value: Double
        /// Round trips a day as priced, a fraction on long haul; equal to
        /// `rotationsPerDay` on a day route.
        public let tripsPerDay: Double

        public init(rotationsPerDay: Int, demand: DemandSystem.ServiceDemand,
                    value: Double, tripsPerDay: Double? = nil) {
            self.rotationsPerDay = rotationsPerDay
            self.demand = demand
            self.value = value
            self.tripsPerDay = tripsPerDay ?? Double(rotationsPerDay)
        }
    }

    /// What one airframe of `spec` is worth on this market per day, demand
    /// and all. Pure and deterministic: it reads `state`, mutates nothing,
    /// creates no flights, writes no ledger entries and consumes no RNG.
    ///
    /// `incumbents` are the routes already on the pair — pass the real ones;
    /// an empty array prices an open market, which is what an open market
    /// is. `reputationMultiplier` is the entrant airline's own
    /// `Reputation.demandMultiplier`, the term `allocate` applies to every
    /// offer.
    public static func airframeDayEstimate(
        origin: AirportSpec, destination: AirportSpec, distanceKm: Int,
        spec: AircraftTypeSpec, fareRatio: Double, serviceTier: ServiceTier,
        reputationMultiplier: Double = 1.0, incumbents: [Route] = [],
        rotationsPerDay: Int? = nil, tripsPerDay: Double? = nil,
        state: GameState, catalog: ContentCatalog,
        basis: RankingBasis = shippedRankingBasis) -> AirframeDayEstimate {
        let rotations = rotationsPerDay ?? FlightSchedulingSystem.roundTripsPerAircraftPerDay(
            distanceKm: distanceKm, spec: spec, ops: catalog.tuning.ops)
        // A fraction, when given, prices long haul flown less than daily.
        let trips = tripsPerDay ?? Double(rotations)
        let demand = DemandSystem.serviceDemand(
            origin: origin.code, destination: destination.code, spec: spec,
            tripsPerDay: trips, fareRatio: fareRatio,
            reputationMultiplier: reputationMultiplier, incumbents: incumbents,
            state: state, catalog: catalog)
        let value = airframeDayValue(
            distanceKm: distanceKm, passengersPerDay: demand.capturedPerDay, spec: spec,
            fareRatio: fareRatio, serviceTier: serviceTier, origin: origin,
            destination: destination, state: state, catalog: catalog,
            rotationsPerDay: rotations, tripsPerDay: tripsPerDay, basis: basis)
        return AirframeDayEstimate(rotationsPerDay: rotations, demand: demand, value: value,
                                   tripsPerDay: trips)
    }

    /// Deterministic candidate scoring: the pool an entrant could plan
    /// against with the incumbents' real offers in the way, gated by
    /// eligibility and archetype geography.
    ///
    /// Until AE-038 the score halved per incumbent (`pool / (n + 1)`), and
    /// the seed scan measured what that did: across 240 two-year campaigns
    /// from eight homes, no rival ever entered a pair the player flew
    /// except New York–Chicago, the one pair large enough to win at half
    /// value — even from Singapore, where five rivals had the player's
    /// home in their candidate set (docs/RIVALS_THAT_COME_TO_YOU_AUDIT.md).
    /// The demand engine gives a second entrant nearer two thirds than a
    /// half, so the AI now asks the engine, and an open pair still scores
    /// exactly as before.
    private func bestMarket(from origin: AirportCode, airline: Airline,
                            spec: AircraftTypeSpec, profile: AIProfile,
                            state: GameState, context: SimContext,
                            tuning: AITuning) -> MarketCandidate? {
        var best: MarketCandidate?
        for candidate in Self.candidateMarkets(from: origin, airline: airline, spec: spec,
                                               profile: profile, state: state,
                                               catalog: context.catalog, tuning: tuning,
                                               basis: rankingBasis) {
            guard let score = candidate.score else { continue }
            if best == nil || score > best!.score! {
                best = candidate
            }
        }
        return best
    }

    /// Whether the route's frequency target exceeds what its assigned
    /// aircraft can fly in a day — the scheduler's own capacity arithmetic.
    private func routeNeedsAnotherAircraft(_ route: Route, state: GameState,
                                           context: SimContext) -> Bool {
        let assigned = route.assignedAircraft.sorted().compactMap { state.aircraft[$0] }
        guard !assigned.isEmpty else { return true }
        // Each airframe at its own type's capacity, as the scheduler sums
        // them (`rotationCapacity`). Multiplying the first airframe's capacity
        // by the fleet count overstated a mixed route — 3 + 1 read as 6 — and
        // left a hot route short. Airframes still on order count here, unlike
        // in the scheduler: one is already coming, so do not buy another.
        let capacity = assigned.reduce(0) { total, aircraft in
            guard let spec = context.catalog.aircraftType(aircraft.typeCode) else { return total }
            return total + FlightSchedulingSystem.roundTripsPerDay(
                spec: spec, on: route, state: state, catalog: context.catalog)
        }
        guard capacity > 0 else { return false }
        return capacity < route.dailyRoundTrips
    }

    private func routeServableBy(_ aircraft: Aircraft, route: Route,
                                 state: GameState, context: SimContext) -> Bool {
        guard let spec = context.catalog.aircraftType(aircraft.typeCode) else { return false }
        return routeServable(by: spec, from: aircraft.location, route: route,
                             state: state, context: context)
    }

    /// Whether an airframe of `spec` standing at `location` could be
    /// assigned to `route`: the assignment validator's own checks, asked
    /// first so a slot is never spent on a refusal.
    private func routeServable(by spec: AircraftTypeSpec, from location: AirportCode,
                               route: Route, state: GameState,
                               context: SimContext) -> Bool {
        let catalog = context.catalog
        if route.distanceKm > spec.rangeKm { return false }
        for end in [route.origin, route.destination] {
            guard let airport = catalog.airport(end) else { return false }
            if airport.runwayClass < spec.runwayRequirement { return false }
        }
        // Rivals fly day routes only: a round trip longer than the day is a
        // long-haul rotation, which their network planning does not price.
        // The assignment validator also refuses an airframe that cannot get
        // to either end (CORESIM-01).
        guard FlightSchedulingSystem.roundTripsPerDay(spec: spec, on: route, state: state,
                                                      catalog: catalog) > 0 else { return false }
        if route.servesAirport(location) { return true }
        guard let here = catalog.airport(location) else { return false }
        return [route.origin, route.destination].contains { end in
            guard let there = catalog.airport(end) else { return false }
            return Geo.distanceKm(from: here.coordinate, to: there.coordinate) <= spec.rangeKm
        }
    }

    /// `canAnswerRequests`: whether another airframe can come this
    /// decision (fleet cap, runway, a non-losing month).
    private func manageRoutes(_ airlineID: AirlineID, profile: AIProfile,
                              canAnswerRequests: Bool,
                              state: inout GameState, context: SimContext,
                              tuning: AITuning) {
        for route in state.routes(of: airlineID) {
            // A route left with no aircraft — its airframes retired, sold or
            // handed back — carries nobody, yet holds its slots at both ends
            // and draws route payroll. Nothing used to close it: retrench
            // looks only at routes with revenue, the load rule needs flying,
            // and an empty route's direct profit is zero, not negative.
            // Crew it with an idle airframe that can serve it, or leave it.
            guard route.isOperating else {
                if let idle = state.fleet(of: airlineID).first(where: {
                    $0.isOperational && $0.assignedRoute == nil && $0.activeFlight == nil
                        && routeServableBy($0, route: route, state: state, context: context)
                }), issue(AssignAircraftToRouteCommand(airline: airlineID, route: route.id,
                                                       aircraftID: idle.id),
                          state: &state, context: context) {
                    continue
                }
                closeRoute(route, airlineID: airlineID, state: &state, context: context)
                continue
            }

            priceRoute(route, airlineID: airlineID, profile: profile,
                       state: &state, context: context, tuning: tuning)

            // Frequency only within what the airframes can rotate. A hot
            // route used to climb a trip a week to the cap of 20 whatever was
            // assigned — one aeroplane flying three trips held the slots of
            // twenty at both ends. One trip above capacity is allowed: it is
            // the request `employ` answers with the next airframe
            // (`routeNeedsAnotherAircraft`) — but only while one can come.
            // At the fleet cap, or while the airline cannot grow, the extra
            // trip flies nothing (demand prices `flyableRoundTrips`) and
            // only kept two movements a day at each end from everyone else.
            // Anything beyond that is handed back.
            let capacity = FlightSchedulingSystem.rotationCapacity(
                route: route, state: state, catalog: context.catalog)
            let ceiling = capacity + (canAnswerRequests ? 1 : 0)
            if capacity > 0, route.dailyRoundTrips > ceiling {
                issue(SetRouteFrequencyCommand(airline: airlineID, route: route.id,
                                               dailyRoundTrips: ceiling),
                      state: &state, context: context)
                continue
            }

            // Frequency: push winners, trim losers — on the recent load
            // factor, not the lifetime one (`recentLoadFactor`).
            guard route.stats.seatsFlown > 500 else { continue }
            let load = Self.recentLoadFactor(of: route)
            if load > tuning.expandLoadFactor,
               route.dailyRoundTrips < 20, route.dailyRoundTrips < ceiling {
                issue(SetRouteFrequencyCommand(airline: airlineID, route: route.id,
                                               dailyRoundTrips: route.dailyRoundTrips + 1),
                      state: &state, context: context)
            } else if load < tuning.shrinkLoadFactor {
                if route.dailyRoundTrips > 1 {
                    issue(SetRouteFrequencyCommand(airline: airlineID, route: route.id,
                                                   dailyRoundTrips: route.dailyRoundTrips - 1),
                          state: &state, context: context)
                } else if route.economicsLastMonth.directOperatingProfit < .zero {
                    closeRoute(route, airlineID: airlineID, state: &state, context: context)
                }
            }
        }
    }

    /// The fare: answer an undercut, and take a cut back once the reason
    /// for it has gone.
    ///
    /// Fares are compared as the demand engine prices them — ticket price
    /// times cabin yield (`DemandSystem.cabinYield`) — and a rival's fare
    /// is read in this route's own cabin terms before the archetype's
    /// response is applied. Comparing economy ticket prices let a
    /// business-heavy cabin post a fare more than 12% "under" a rival while
    /// charging more in effect, and the rival dumped its fare to its floor.
    ///
    /// A response only ever lowers the fare: the premium rule
    /// (`max(1.1 × ref, 1.15 × competitor)`) could otherwise answer an
    /// undercut with a rise.
    ///
    /// Recovery: a cut used to be permanent — nothing raised a fare again —
    /// so one undercut for a week, then leaving, held a rival 30% under its
    /// own fare for good. The fare now climbs back by at most
    /// `fareRecoveryStep` a decision toward the archetype's own fare, or
    /// toward its answer to whoever is still the cheapest on the pair if
    /// that is lower. The answer to a standing competitor fare is a fixed
    /// point of both branches, so the two do not oscillate.
    private func priceRoute(_ route: Route, airlineID: AirlineID, profile: AIProfile,
                            state: inout GameState, context: SimContext, tuning: AITuning) {
        let catalog = context.catalog
        // Competitors actually flying the pair: an empty route's fare sells
        // no seats, and answering it let a player crash a rival's fare with
        // a route it never put an aircraft on. In route-id order, so the
        // floating-point minimum is the same every run.
        let rivals = state.orderedRouteIDs.compactMap { state.routes[$0] }.filter {
            $0.airline != airlineID && $0.isOperating
                && $0.sameMarket(origin: route.origin, destination: route.destination)
        }
        let ownYield = DemandSystem.cabinYield(route: route, state: state, catalog: catalog)
        let cheapest = rivals.map {
            $0.ticketPrice.asDouble * DemandSystem.cabinYield(route: $0, state: state,
                                                              catalog: catalog) / ownYield
        }.min()
        let reference = DemandSystem.referenceFare(distanceKm: route.distanceKm,
                                                   tuning: catalog.tuning.demand)
        let current = route.ticketPrice.asDouble
        var fare: Double?
        if let cheapest, cheapest < current * (1 - tuning.undercutResponseThreshold) {
            let response = profile.priceResponse(referenceFare: reference,
                                                 competitorFare: cheapest)
            if response < current { fare = response }
        } else {
            let own = reference * profile.priceFactor
            let recovery = cheapest.map {
                min(own, profile.priceResponse(referenceFare: reference, competitorFare: $0))
            } ?? own
            if recovery > current * (1 + Self.fareRecoveryDeadband) {
                fare = min(recovery, current * (1 + Self.fareRecoveryStep))
            }
        }
        guard let fare else { return }
        let price = Money(rounding: fare)
        if price != route.ticketPrice {
            issue(SetRoutePriceCommand(airline: airlineID, route: route.id, ticketPrice: price),
                  state: &state, context: context)
        }
    }

    // MARK: Fleet

    /// `cashFloor` is what must still be in the bank after the signing or
    /// the purchase; an outlay that would breach it waits for a richer
    /// month, or is borrowed for, as the archetype allows.
    private func acquireAircraft(_ airlineID: AirlineID, profile: AIProfile,
                                 state: inout GameState, context: SimContext,
                                 tuning: AITuning, cashFloor: Money) {
        let catalog = context.catalog
        // Cheapest type in the preferred categories (deterministic order)
        // that has somewhere to go from home, where it is delivered: a hot
        // route asking for an airframe it can serve, or a market worth
        // opening. The cheapest type was bought regardless, and an airframe
        // with nowhere to go sat idle on its lease (the audit's AV90 at
        // Jakarta: five markets served, eleven out of its range).
        let airline = state.airlines[airlineID]!
        let candidates = catalog.orderedAircraftTypeCodes
            .compactMap { catalog.aircraftTypes[$0] }
            .filter { profile.preferredCategories.contains($0.category) }
            .sorted { ($0.listPrice, $0.code) < ($1.listPrice, $1.code) }
        guard let type = candidates.first(where: { spec in
            hasDestination(spec, at: airline.homeAirport, airline: airline,
                           profile: profile, state: state, context: context, tuning: tuning)
        }) else { return }
        let balance = state.ledger.balance(of: airlineID)

        if profile.prefersLeasing, balance - type.leaseMonthly >= cashFloor {
            if issue(LeaseAircraftCommand(lessee: airlineID, type: type.code,
                                          termMonths: 60),
                     state: &state, context: context) { return }
        }
        let price = FleetEconomics.usedPrice(
            type: type, ageYears: Double(profile.usedAgeYears),
            condition: FleetEconomics.usedMarketCondition(
                ageYears: Double(profile.usedAgeYears), tuning: catalog.tuning.fleet),
            tuning: catalog.tuning.fleet)
        if balance - price >= cashFloor,
           issue(BuyUsedAircraftCommand(buyer: airlineID, type: type.code,
                                        ageYears: profile.usedAgeYears),
                 state: &state, context: context) { return }

        // Affordable, but it would breach the floor: wait for a richer
        // month. Not affordable at all: borrow if the archetype tolerates
        // debt, sized to the purchase as before (the leveraged archetypes'
        // growth is what the campaign twins and journeys are pinned on).
        guard balance < price else { return }
        let need = price - balance + Money(rounding: price.asDouble * 0.2)
        guard need > .zero,
              CreditMath.debtRatio(of: airline, state: state, additional: need)
                  <= profile.maxComfortableDebtRatio else { return }
        if issue(TakeLoanCommand(airline: airlineID, amount: need, termMonths: 72),
                 state: &state, context: context) {
            _ = issue(BuyUsedAircraftCommand(buyer: airlineID, type: type.code,
                                             ageYears: profile.usedAgeYears),
                      state: &state, context: context)
        }
    }

    /// Whether a new airframe of `spec` at `location` would have work: a
    /// hot route that needs another airframe and that it could serve, or
    /// a scored market from there.
    private func hasDestination(_ spec: AircraftTypeSpec, at location: AirportCode,
                                airline: Airline, profile: AIProfile, state: GameState,
                                context: SimContext, tuning: AITuning) -> Bool {
        if state.routes(of: airline.id).contains(where: {
            isHot($0, tuning: tuning)
                && routeNeedsAnotherAircraft($0, state: state, context: context)
                && routeServable(by: spec, from: location, route: $0,
                                 state: state, context: context)
        }) { return true }
        return Self.candidateMarkets(from: location, airline: airline, spec: spec,
                                     profile: profile, state: state,
                                     catalog: context.catalog, tuning: tuning,
                                     basis: rankingBasis)
            .contains { $0.score != nil }
    }

    /// Runs a command through its own validator — the same path as the
    /// player, minus the engine queue (systems act at their pipeline slot).
    @discardableResult
    private func issue(_ command: some Command, state: inout GameState,
                       context: SimContext) -> Bool {
        guard command.validate(state: state, catalog: context.catalog) == nil else {
            return false
        }
        command.apply(state: &state, context: context)
        return true
    }
}

public struct AITuning: Equatable, Codable, Sendable {
    public let decisionIntervalDays: Int
    public let retrenchRunwayMonths: Double
    public let expandLoadFactor: Double
    public let shrinkLoadFactor: Double
    public let undercutResponseThreshold: Double
    public let candidateMarketLimit: Int
    /// Minimum expected own-share daily demand to open a market.
    public let minViableDailyDemand: Double
    public let initialRoundTrips: Int
    public let maxFleetPerAirline: Int

    public init(decisionIntervalDays: Int, retrenchRunwayMonths: Double,
                expandLoadFactor: Double, shrinkLoadFactor: Double,
                undercutResponseThreshold: Double, candidateMarketLimit: Int,
                minViableDailyDemand: Double, initialRoundTrips: Int,
                maxFleetPerAirline: Int) {
        self.decisionIntervalDays = decisionIntervalDays
        self.retrenchRunwayMonths = retrenchRunwayMonths
        self.expandLoadFactor = expandLoadFactor
        self.shrinkLoadFactor = shrinkLoadFactor
        self.undercutResponseThreshold = undercutResponseThreshold
        self.candidateMarketLimit = candidateMarketLimit
        self.minViableDailyDemand = minViableDailyDemand
        self.initialRoundTrips = initialRoundTrips
        self.maxFleetPerAirline = maxFleetPerAirline
    }

    public static let standard = AITuning(
        decisionIntervalDays: 7, retrenchRunwayMonths: 1.5,
        expandLoadFactor: 0.82, shrinkLoadFactor: 0.35,
        undercutResponseThreshold: 0.12, candidateMarketLimit: 16,
        minViableDailyDemand: 140, initialRoundTrips: 2,
        maxFleetPerAirline: 40)
}
