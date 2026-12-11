/// Snapshot read models (docs/UI_ARCHITECTURE.md §1): the derived numbers
/// the UI presents, computed in Core so every screen shows exactly what the
/// simulation used — and so they are testable without a device.
/// Views format; they never calculate.

public struct DashboardModel: Equatable, Sendable {
    public let airlineName: String
    public let era: Era
    public let cash: Money
    public let netWorth: Money
    public let fleetCount: Int
    public let routeCount: Int
    public let destinationCount: Int
    public let reputationScore: Double
    public let lastMonthNetProfit: Money?
    public let lastMonthRevenue: Money?
    public let fuelPricePerTon: Money
    public let economicIndex: Double
    public let activeEventCount: Int
    /// The player's own aeroplanes in the air right now.
    ///
    /// This was `flights.count` — every flight in the world dictionary, which
    /// is every airline's, in every phase including scheduled and boarding.
    /// It reported 34 for a player with nothing airborne (tasks/BUGS.md
    /// BUG-027).
    public let liveFlightCount: Int
    public let gameOver: Bool
}

public struct RouteCardModel: Equatable, Sendable {
    public let id: RouteID
    public let origin: AirportCode
    public let destination: AirportCode
    public let distanceKm: Int
    public let dailyRoundTrips: Int
    public let ticketPrice: Money
    /// Fare as a multiple of the market reference fare (1.0 = reference).
    public let farePosition: Double
    public let assignedAircraftCount: Int
    public let loadFactor: Double
    public let punctuality: Double
    public let completionRate: Double
    /// Closed previous month; the comparable figure.
    public let lastMonthProfit: Money
    public let lastMonthPassengers: Int64
    /// Cost breakdown for "why did this route make/lose money".
    public let lastMonthBreakdown: RouteMonthEconomics
    /// The month in progress, so a route that opened three days ago has a
    /// story instead of a column of zeros (UIUX_FORENSIC_AUDIT UI-002).
    /// Partial by definition — it is what has happened so far this month.
    public let thisMonthBreakdown: RouteMonthEconomics
    public let thisMonthProfit: Money
    public let thisMonthPassengers: Int64
    /// True before the route's first month has ever closed: `lastMonth*` is
    /// then structurally zero rather than a real result, and a screen must
    /// say so instead of reporting a loss of nothing.
    public let hasClosedMonth: Bool
    /// Whether any flight has ever operated or been cancelled on this route.
    ///
    /// `RouteStats` answers "perfect" for punctuality and completion with no
    /// history, which is right for the reputation maths that consumes it and
    /// wrong on a screen: a route with no aircraft was rendering **100%
    /// punctuality, 100% completion** three rows under a banner saying it was
    /// not flying (AE-033 audit §6.2). A screen that knows the record is
    /// empty can say so instead of inventing a perfect one.
    public let hasFlown: Bool
    /// What the airports charge this route per flight, for the size of
    /// aircraft it flies — nil until an aircraft is assigned. The fee line
    /// on the route screen had a number and no reason (AE-040); this is
    /// the reason, from the same content the flight system charges.
    public var feeTerms: FeeTerms? = nil
    /// The route's ends where the airline has a transfer centre open: the
    /// hubs its connecting travellers change at ("of which 120 connecting
    /// via ARN"). Empty on a point-to-point route.
    public var connectingVia: [AirportCode] = []
    /// Of today's demand, travellers connecting at one of those hubs.
    public var connectingToday: Int = 0
}

/// The airport charges behind a route's fee line: each end's movement fee
/// for the assigned aircraft's size, and each end's per-passenger fee.
public struct FeeTerms: Equatable, Sendable {
    public let originMovement: Money
    public let destinationMovement: Money
    public let originPassenger: Money
    public let destinationPassenger: Money
    public let seats: Int

    public init(originMovement: Money, destinationMovement: Money,
                originPassenger: Money, destinationPassenger: Money, seats: Int) {
        self.originMovement = originMovement
        self.destinationMovement = destinationMovement
        self.originPassenger = originPassenger
        self.destinationPassenger = destinationPassenger
        self.seats = seats
    }
}

public struct FleetCardModel: Equatable, Sendable {
    public let id: AircraftID
    public let typeCode: AircraftTypeCode
    public let typeName: String
    public let category: AircraftCategory
    public let status: AircraftStatus
    public let ownershipDescription: OwnershipSummary
    public let location: AirportCode
    public let assignedRoute: RouteID?
    public let ageYears: Double
    public let condition: Double
    public let reliability: Double
    public let totalFlightHours: Double

    public enum OwnershipSummary: Equatable, Sendable {
        case owned(bookValue: Money)
        case leased(monthlyRate: Money, monthsRemaining: Int)
    }
}

public struct FinanceModel: Equatable, Sendable {
    public let cash: Money
    public let netWorth: Money
    public let totalDebt: Money
    public let debtRatio: Double
    /// Oldest-first, bounded to statement history.
    public let monthlySeries: [MonthPoint]
    public let loans: [Loan]
    public let lifetimeNetProfit: Money

    public struct MonthPoint: Equatable, Sendable {
        public let year: Int
        public let month: Int
        public let revenue: Money
        public let expenses: Money   // negative
        public let netProfit: Money
    }
}

extension GameState {
    /// The player dashboard; nil before an airline exists.
    public func dashboardModel() -> DashboardModel? {
        guard let player = playerAirline else { return nil }
        let routes = routes(of: player.id)
        var destinationSet = Set<AirportCode>()
        for route in routes {
            destinationSet.insert(route.origin)
            destinationSet.insert(route.destination)
        }
        let latest = finance.byAirline[player.id]?.latest
        return DashboardModel(
            airlineName: player.name,
            era: progression.era,
            cash: ledger.balance(of: player.id),
            netWorth: CreditMath.assets(of: player.id, state: self)
                - CreditMath.totalDebt(of: player),
            fleetCount: fleet(of: player.id).count,
            routeCount: routes.count,
            destinationCount: destinationSet.count,
            reputationScore: player.reputation.score,
            lastMonthNetProfit: latest?.netProfit,
            lastMonthRevenue: latest?.operatingRevenue,
            fuelPricePerTon: world.fuelPricePerTon,
            economicIndex: world.economicIndex,
            activeEventCount: world.activeEvents.filter {
                $0.isActive(at: clock.now)
            }.count,
            liveFlightCount: airborneFlightCount(for: player.id),
            gameOver: progression.gameOver)
    }

    /// Route cards for an airline, deterministic order.
    public func routeCards(for airline: AirlineID,
                           catalog: ContentCatalog) -> [RouteCardModel] {
        let hubs = Set(airlines[airline]?.designatedHubs ?? [])
        return routes(of: airline).map { (route: Route) -> RouteCardModel in
            let reference = DemandSystem.referenceFare(
                distanceKm: route.distanceKm, tuning: catalog.tuning.demand)
            var card = RouteCardModel(
                id: route.id, origin: route.origin, destination: route.destination,
                distanceKm: route.distanceKm, dailyRoundTrips: route.dailyRoundTrips,
                ticketPrice: route.ticketPrice,
                farePosition: reference > 0 ? route.ticketPrice.asDouble / reference : 1,
                assignedAircraftCount: route.assignedAircraft.count,
                loadFactor: route.stats.loadFactor,
                punctuality: route.stats.punctuality,
                completionRate: route.stats.completionRate,
                lastMonthProfit: route.economicsLastMonth.directOperatingProfit,
                lastMonthPassengers: route.economicsLastMonth.passengers,
                lastMonthBreakdown: route.economicsLastMonth,
                thisMonthBreakdown: route.economicsThisMonth,
                thisMonthProfit: route.economicsThisMonth.directOperatingProfit,
                thisMonthPassengers: route.economicsThisMonth.passengers,
                // A month that closed leaves a trace even when it lost money:
                // some flight flew, or some cost posted. All-zero means the
                // route has not yet lived through a close.
                hasClosedMonth: route.economicsLastMonth != RouteMonthEconomics(),
                hasFlown: route.stats.totalFlights > 0,
                feeTerms: feeTerms(for: route, catalog: catalog))
            card.connectingVia = [route.origin, route.destination].filter { hubs.contains($0) }
            card.connectingToday = route.connectionsToday?.booked ?? 0
            return card
        }
    }

    /// The airport charges a route pays per flight, for its first assigned
    /// aircraft's size (the type the scheduler times the route to).
    public func feeTerms(for route: Route, catalog: ContentCatalog) -> FeeTerms? {
        guard let first = route.assignedAircraft.sorted().first,
              let aircraft = aircraft[first],
              let spec = catalog.aircraftType(aircraft.typeCode),
              let origin = catalog.airport(route.origin),
              let destination = catalog.airport(route.destination) else { return nil }
        let ops = catalog.tuning.ops
        return FeeTerms(originMovement: origin.movementFee(for: spec, ops: ops),
                        destinationMovement: destination.movementFee(for: spec, ops: ops),
                        originPassenger: origin.passengerFee,
                        destinationPassenger: destination.passengerFee,
                        seats: aircraft.cabin(for: spec).totalSeats)
    }

    /// Fleet cards for an airline, deterministic order.
    public func fleetCards(for airline: AirlineID,
                           catalog: ContentCatalog) -> [FleetCardModel] {
        fleet(of: airline).compactMap { aircraft in
            guard let spec = catalog.aircraftType(aircraft.typeCode) else { return nil }
            let ownership: FleetCardModel.OwnershipSummary
            switch aircraft.ownership {
            case .owned(let book):
                ownership = .owned(bookValue: book)
            case .leased(let rate, let remaining):
                ownership = .leased(monthlyRate: rate, monthsRemaining: remaining)
            }
            return FleetCardModel(
                id: aircraft.id, typeCode: aircraft.typeCode,
                typeName: "\(spec.manufacturer) \(spec.model)",
                category: spec.category, status: aircraft.status,
                ownershipDescription: ownership, location: aircraft.location,
                assignedRoute: aircraft.assignedRoute, ageYears: aircraft.ageYears,
                condition: aircraft.condition,
                reliability: aircraft.currentReliability(type: spec,
                                                         tuning: catalog.tuning.fleet),
                totalFlightHours: aircraft.totalFlightHours)
        }
    }

    public func financeModel(for airline: AirlineID) -> FinanceModel? {
        guard let a = airlines[airline] else { return nil }
        let history = finance.byAirline[airline]
        let series = (history?.statements ?? []).map { statement in
            FinanceModel.MonthPoint(year: statement.year, month: statement.month,
                                    revenue: statement.operatingRevenue,
                                    expenses: statement.operatingExpenses,
                                    netProfit: statement.netProfit)
        }
        return FinanceModel(
            cash: ledger.balance(of: airline),
            netWorth: CreditMath.assets(of: airline, state: self)
                - CreditMath.totalDebt(of: a),
            totalDebt: CreditMath.totalDebt(of: a),
            debtRatio: CreditMath.debtRatio(of: a, state: self),
            monthlySeries: series,
            loans: a.loans,
            lifetimeNetProfit: history?.lifetimeNetProfit ?? .zero)
    }
}

// MARK: - Summaries

/// What the whole route network is doing, in one value.
///
/// Every screen that wanted this was deriving it from `routeCards` in a view
/// body — which is O(routes) per render on a pump that publishes four
/// snapshots a second, and which meant Home, the Routes board and the map
/// could each answer "how is the network doing" slightly differently. It is
/// computed once, here, from the same routes the simulation ran.
public struct NetworkSummary: Equatable, Sendable {
    public let routeCount: Int
    /// Routes whose month to date is in profit.
    public let profitableRoutes: Int
    /// Routes losing money right now. Not the inverse of profitable: a route
    /// that has flown nothing yet is neither.
    public let losingRoutes: Int
    /// Open routes with no aircraft on them — capacity the player has paid
    /// slots for and is not using.
    public let idleRoutes: Int
    /// Seats sold over seats flown, across the network, over the routes'
    /// lifetimes — the same basis `RouteCardModel.loadFactor` reports, so the
    /// board and its rows cannot disagree. Nil before anything has flown,
    /// because zero would read as "empty aeroplanes" rather than "no
    /// aeroplanes".
    public let averageLoadFactor: Double?
    public let liveFlights: Int
    public let monthToDateProfit: Money
    /// Ticket revenue booked this month across the network.
    public let monthToDateRevenue: Money
    /// Direct operating costs — fuel, airport fees, crew. Positive.
    public let monthToDateCosts: Money
    public let destinations: Int
    /// Of the month's passengers and ticket revenue: travellers connecting
    /// at the airline's hubs (counted on each leg they fly) and their share
    /// of it. Zero on a point-to-point network.
    public var monthToDateConnectingPassengers: Int64 = 0
    public var monthToDateConnectingRevenue: Money = .zero

    public init(routeCount: Int, profitableRoutes: Int, losingRoutes: Int,
                idleRoutes: Int, averageLoadFactor: Double?, liveFlights: Int,
                monthToDateProfit: Money, monthToDateRevenue: Money,
                monthToDateCosts: Money, destinations: Int) {
        self.routeCount = routeCount
        self.profitableRoutes = profitableRoutes
        self.losingRoutes = losingRoutes
        self.idleRoutes = idleRoutes
        self.averageLoadFactor = averageLoadFactor
        self.liveFlights = liveFlights
        self.monthToDateProfit = monthToDateProfit
        self.monthToDateRevenue = monthToDateRevenue
        self.monthToDateCosts = monthToDateCosts
        self.destinations = destinations
    }
}

/// What the fleet is doing, in one value.
public struct FleetSummary: Equatable, Sendable {
    public let total: Int
    /// Flying a route today.
    public let assigned: Int
    /// Active, airworthy and doing nothing — the number that costs money.
    public let idle: Int
    public let inMaintenance: Int
    public let onOrder: Int
    /// Assigned over airworthy. Nil with no airworthy aircraft, so a fleet of
    /// nothing does not report 0% utilisation as though it were a failure.
    public let utilization: Double?
    public let averageAgeYears: Double?
    public let averageCondition: Double?
    /// Book value of owned aircraft. Leased aircraft are not an asset.
    public let ownedValue: Money
    public let leasedCount: Int
    /// Monthly lease bill, which is the fleet cost a player can actually act on.
    public let monthlyLeaseCost: Money

    public init(total: Int, assigned: Int, idle: Int, inMaintenance: Int,
                onOrder: Int, utilization: Double?, averageAgeYears: Double?,
                averageCondition: Double?, ownedValue: Money, leasedCount: Int,
                monthlyLeaseCost: Money) {
        self.total = total
        self.assigned = assigned
        self.idle = idle
        self.inMaintenance = inMaintenance
        self.onOrder = onOrder
        self.utilization = utilization
        self.averageAgeYears = averageAgeYears
        self.averageCondition = averageCondition
        self.ownedValue = ownedValue
        self.leasedCount = leasedCount
        self.monthlyLeaseCost = monthlyLeaseCost
    }
}

extension GameState {
    /// Aeroplanes of `airline` currently in the air.
    ///
    /// Airborne means airborne: a flight that is boarding, turning round or
    /// merely scheduled is not traffic the player can watch move. Shared by
    /// `dashboardModel` and `networkSummary` so the two cannot disagree.
    public func airborneFlightCount(for airline: AirlineID) -> Int {
        // A flight carries no airline of its own; it belongs to whoever owns
        // its route.
        let ownRoutes = Set(routes(of: airline).map(\.id))
        var live = 0
        for id in orderedFlightIDs {
            guard let flight = flights[id], ownRoutes.contains(flight.route) else { continue }
            if case .enRoute = flight.phase { live += 1 }
        }
        return live
    }

    /// The network at a glance. Deterministic; derived from the same routes
    /// and flights the simulation stepped.
    public func networkSummary(for airline: AirlineID) -> NetworkSummary {
        let routes = self.routes(of: airline)
        var profitable = 0, losing = 0, idle = 0
        var monthToDate = Money.zero
        var revenue = Money.zero
        var costs = Money.zero
        var destinations = Set<AirportCode>()

        // Load factor is weighted by seats flown rather than averaged over
        // routes: one daily widebody and one weekly turboprop are not two
        // equal opinions about how full the airline is.
        var seatsSold: Int64 = 0
        var seatsFlown: Int64 = 0

        for route in routes {
            let economics = route.economicsThisMonth
            let profit = economics.directOperatingProfit
            monthToDate = monthToDate + profit
            revenue = revenue + Money(cents: economics.revenueCents)
            // Costs are stored positive and summed positive: a screen showing
            // "costs" wants a magnitude, not a negative number to re-sign.
            costs = costs + Money(cents: economics.fuelCents
                                  + economics.feesCents + economics.crewCents
                                  + economics.serviceCents)
            if profit.isNegative {
                losing += 1
            } else if profit.cents > 0 {
                profitable += 1
            }
            if route.assignedAircraft.isEmpty { idle += 1 }
            destinations.insert(route.origin)
            destinations.insert(route.destination)

            if route.stats.seatsFlown > 0 {
                seatsFlown += route.stats.seatsFlown
                seatsSold += route.stats.passengersCarried
            }
        }

        let live = airborneFlightCount(for: airline)

        var summary = NetworkSummary(
            routeCount: routes.count, profitableRoutes: profitable,
            losingRoutes: losing, idleRoutes: idle,
            averageLoadFactor: seatsFlown > 0
                ? Double(seatsSold) / Double(seatsFlown) : nil,
            liveFlights: live, monthToDateProfit: monthToDate,
            monthToDateRevenue: revenue, monthToDateCosts: costs,
            destinations: destinations.count)
        summary.monthToDateConnectingPassengers = routes.reduce(0) {
            $0 + ($1.economicsThisMonth.connectingPassengers ?? 0)
        }
        summary.monthToDateConnectingRevenue = Money(cents: routes.reduce(0) {
            $0 + ($1.economicsThisMonth.connectingRevenueCents ?? 0)
        })
        return summary
    }

    /// The fleet at a glance.
    public func fleetSummary(for airline: AirlineID) -> FleetSummary {
        let aircraft = fleet(of: airline)
        var assigned = 0, idle = 0, maintenance = 0, onOrder = 0, leased = 0
        var ageTotal = 0.0, conditionTotal = 0.0, airworthy = 0
        var owned = Money.zero
        var leaseBill = Money.zero

        for unit in aircraft {
            switch unit.status {
            case .ordered: onOrder += 1
            case .inMaintenance: maintenance += 1
            case .active:
                airworthy += 1
                if unit.assignedRoute == nil { idle += 1 } else { assigned += 1 }
            }
            // Age and condition describe every aircraft the airline owns,
            // including one waiting for its check — that is exactly when its
            // condition matters most.
            if !unit.status.isOnOrder {
                ageTotal += unit.ageYears
                conditionTotal += unit.condition
            }
            switch unit.ownership {
            case .owned(let book): owned = owned + book
            case .leased(let rate, _):
                leased += 1
                leaseBill = leaseBill + rate
            }
        }

        let delivered = aircraft.count - onOrder
        return FleetSummary(
            total: aircraft.count, assigned: assigned, idle: idle,
            inMaintenance: maintenance, onOrder: onOrder,
            utilization: airworthy > 0
                ? Double(assigned) / Double(airworthy) : nil,
            averageAgeYears: delivered > 0 ? ageTotal / Double(delivered) : nil,
            averageCondition: delivered > 0 ? conditionTotal / Double(delivered) : nil,
            ownedValue: owned, leasedCount: leased, monthlyLeaseCost: leaseBill)
    }
}

// MARK: - Why a route makes or loses money

/// A route's economics, said in one sentence (MASTER PROMPT 4 §13).
///
/// The Route Detail screen showed a player every number that goes into a
/// route's profit and left them to work out which one was responsible. That is
/// the wrong division of labour: the simulation knows exactly which term
/// dominates, and a management game's job is to make a decision legible, not
/// to hand over a spreadsheet.
///
/// Every verdict is derived from the route's own recorded figures. Nothing
/// here estimates, models or guesses — if the data cannot support a claim, the
/// verdict is `.tooEarly` rather than a plausible-sounding sentence.
public struct RouteVerdict: Equatable, Sendable {
    public enum Standing: Equatable, Sendable {
        case earning
        case losing
        /// Open, but not yet flying — nothing to judge.
        case idle
        /// Flying, but not for long enough to attribute anything.
        case tooEarly
    }

    /// What is chiefly responsible. Ordered by how much a player can act on it.
    public enum Driver: Equatable, Sendable {
        /// Seats are going out empty.
        case loadFactor(Double)
        /// The fare sits below what the market bears.
        case fareBelowMarket(position: Double)
        /// The fare is high enough to be suppressing demand.
        case fareAboveMarket(position: Double)
        /// Airport fees are eating the revenue.
        case fees(shareOfRevenue: Double)
        /// Fuel is eating the revenue.
        case fuel(shareOfRevenue: Double)
        /// Flights are not completing.
        case cancellations(completionRate: Double)
        /// Full aeroplanes, which is the whole game.
        case strongDemand(loadFactor: Double)
    }

    public let standing: Standing
    /// Nil for `.idle` and `.tooEarly`, where there is nothing to attribute.
    public let primary: Driver?
    /// A secondary contributor, when one stands out. Often nil.
    public let secondary: Driver?

    public init(standing: Standing, primary: Driver? = nil,
                secondary: Driver? = nil) {
        self.standing = standing
        self.primary = primary
        self.secondary = secondary
    }
}

extension RouteCardModel {
    /// Why this route earns or loses, from its own recorded month.
    ///
    /// Thresholds are deliberately generous. A verdict that fires on every
    /// route says nothing, and one that claims a cause on thin evidence is
    /// worse than silence — so the bar for naming a driver is that the figure
    /// is genuinely out of the ordinary, not merely on one side of average.
    public var verdict: RouteVerdict {
        // Order matters. An unflown route has no economics to explain, and
        // saying "low load factor" about an aeroplane that never left would
        // be technically true and completely useless.
        guard assignedAircraftCount > 0 else {
            return RouteVerdict(standing: .idle)
        }
        let economics = thisMonthBreakdown
        guard economics.passengers > 0 || economics.revenueCents > 0 else {
            return RouteVerdict(standing: .tooEarly)
        }

        let revenue = Double(economics.revenueCents)
        let feeShare = revenue > 0 ? Double(economics.feesCents) / revenue : 0
        let fuelShare = revenue > 0 ? Double(economics.fuelCents) / revenue : 0
        let profitable = thisMonthProfit.cents > 0

        var drivers: [(RouteVerdict.Driver, Double)] = []

        if profitable {
            // What is going right, strongest first.
            if loadFactor >= 0.75 {
                drivers.append((.strongDemand(loadFactor: loadFactor), loadFactor))
            }
            if farePosition >= 1.1 {
                drivers.append((.fareAboveMarket(position: farePosition),
                                farePosition - 1))
            }
        } else {
            // What is going wrong. The weight is "how far past the threshold",
            // so the sentence names the term that is actually dominant rather
            // than whichever was checked first.
            if loadFactor < 0.55 {
                drivers.append((.loadFactor(loadFactor), 0.55 - loadFactor))
            }
            if feeShare > 0.30 {
                drivers.append((.fees(shareOfRevenue: feeShare), feeShare - 0.30))
            }
            if fuelShare > 0.45 {
                drivers.append((.fuel(shareOfRevenue: fuelShare), fuelShare - 0.45))
            }
            if farePosition < 0.85 {
                drivers.append((.fareBelowMarket(position: farePosition),
                                0.85 - farePosition))
            }
            if completionRate < 0.90 && completionRate > 0 {
                drivers.append((.cancellations(completionRate: completionRate),
                                0.90 - completionRate))
            }
        }

        let ranked = drivers.sorted { $0.1 > $1.1 }.map(\.0)
        return RouteVerdict(standing: profitable ? .earning : .losing,
                            primary: ranked.first,
                            secondary: ranked.dropFirst().first)
    }
}
