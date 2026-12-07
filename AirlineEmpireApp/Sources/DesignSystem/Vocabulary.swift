import SwiftUI
import AirlineEmpireCore

/// The player's vocabulary (docs/UIUX_FORENSIC_AUDIT.md UI-020).
///
/// Core's enums are model vocabulary: `northAmerica`, `efficientTurnarounds`,
/// `veryLarge`, `firstProfitableMonth`. Those names are correct in a domain
/// model and wrong on a screen — the game was telling players
/// "Milestone: firstProfitableMonth" and "Tourism boom — southeastAsia".
///
/// Naming is presentation, so it lives here rather than in Core, and it lives
/// in *one* file so that a region has the same name on the map, in the feed,
/// in a mission and in an event list. Every screen goes through `Vocab`;
/// nothing calls `String(describing:)` or `rawValue` on a model enum again.
enum Vocab {

    // MARK: - World

    static func region(_ region: WorldRegion) -> String {
        switch region {
        case .northAmerica: "North America"
        case .southAmerica: "South America"
        case .europe: "Europe"
        case .middleEast: "the Middle East"
        case .africa: "Africa"
        case .southAsia: "South Asia"
        case .eastAsia: "East Asia"
        case .southeastAsia: "Southeast Asia"
        case .oceania: "Oceania"
        }
    }

    static func season(_ season: Season) -> String {
        switch season {
        case .winter: "Winter"
        case .spring: "Spring"
        case .summer: "Summer"
        case .autumn: "Autumn"
        }
    }

    static func weatherRisk(_ risk: WeatherRisk) -> String {
        switch risk {
        case .low: "Calm skies"
        case .moderate: "Some storms"
        case .high: "Rough weather"
        case .severe: "Storm belt"
        }
    }

    static func runway(_ runway: RunwayClass) -> String {
        switch runway {
        case .small: "Short runway"
        case .medium: "Medium runway"
        case .large: "Long runway"
        case .veryLarge: "Very long runway"
        }
    }

    /// What a runway class means for the player's fleet, which is the only
    /// reason the class is on screen at all.
    static func runwayDetail(_ runway: RunwayClass) -> String {
        switch runway {
        case .small: "Turboprops only"
        case .medium: "Up to regional jets"
        case .large: "Up to narrowbodies"
        case .veryLarge: "Widebodies welcome"
        }
    }

    // MARK: - Fleet

    static func category(_ category: AircraftCategory) -> String {
        switch category {
        case .turboprop: "Turboprop"
        case .regionalJet: "Regional jet"
        case .narrowbody: "Narrowbody"
        case .largeNarrowbody: "Large narrowbody"
        case .widebody: "Widebody"
        case .largeWidebody: "Large widebody"
        }
    }

    /// A glyph per class, so a fleet list reads as aircraft rather than as
    /// rows. SF Symbols only — the project ships no custom art yet.
    static func categoryIcon(_ category: AircraftCategory) -> String {
        switch category {
        case .turboprop, .regionalJet: "airplane"
        case .narrowbody, .largeNarrowbody: "airplane.departure"
        case .widebody, .largeWidebody: "airplane.circle.fill"
        }
    }

    static func serviceTier(_ tier: ServiceTier) -> String {
        switch tier {
        case .basic: "Basic"
        case .standard: "Standard"
        case .premium: "Premium"
        }
    }

    /// What choosing a tier actually does, so the choice is informed. The
    /// numbers (per-passenger cost, target) come from Core on the screen —
    /// this copy stays qualitative so tuning has one owner.
    static func serviceTierDetail(_ tier: ServiceTier) -> String {
        switch tier {
        case .basic:
            "Cheapest per passenger. The service reputation target sits below the market, so this is for a carrier that is honest about a no-frills product."
        case .standard:
            "The middle. Costs and expectations both sit at the market's level."
        case .premium:
            "Most expensive per passenger, and the only tier whose service reputation target sits above the market. Premium fares need it."
        }
    }

    // MARK: - Livery

    /// Core names a livery; the app decides what that looks like. The values
    /// are chosen to stay apart from one another on the map's dark ocean and
    /// to hold up against both appearances.
    static func liveryColor(_ livery: Livery) -> Color {
        switch livery {
        case .azure: AETheme.accent
        case .ember: Color(red: 0.95, green: 0.55, blue: 0.20)
        case .jade: Color(red: 0.16, green: 0.70, blue: 0.48)
        case .crimson: Color(red: 0.87, green: 0.24, blue: 0.32)
        case .violet: Color(red: 0.56, green: 0.36, blue: 0.87)
        case .slate: Color(red: 0.49, green: 0.56, blue: 0.65)
        case .gold: Color(red: 0.86, green: 0.70, blue: 0.20)
        case .teal: Color(red: 0.16, green: 0.62, blue: 0.68)
        }
    }

    static func livery(_ livery: Livery) -> String {
        switch livery {
        case .azure: "Azure"
        case .ember: "Ember"
        case .jade: "Jade"
        case .crimson: "Crimson"
        case .violet: "Violet"
        case .slate: "Slate"
        case .gold: "Gold"
        case .teal: "Teal"
        }
    }

    // MARK: - Airlines

    static func archetype(_ archetype: AIArchetype) -> String {
        switch archetype {
        case .lowCost: "Low-cost"
        case .premium: "Premium"
        case .regional: "Regional"
        case .conservative: "Conservative"
        case .expansionist: "Expansionist"
        }
    }

    /// How this rival plays, so a competitor reads as a character.
    static func archetypeDetail(_ archetype: AIArchetype) -> String {
        switch archetype {
        case .lowCost: "Undercuts on fare and expects volume to follow"
        case .premium: "Charges up and defends the product"
        case .regional: "Sticks to short markets it knows"
        case .conservative: "Grows slowly, rarely overreaches"
        case .expansionist: "Opens markets fast, worries later"
        }
    }

    // MARK: - Progression

    static func era(_ era: Era) -> String {
        switch era {
        case .startup: "Startup"
        case .regional: "Regional"
        case .national: "National"
        case .international: "International"
        case .empire: "Empire"
        }
    }

    static func eraDetail(_ era: Era) -> String {
        switch era {
        case .startup: "One aircraft, one route, everything to prove"
        case .regional: "A real regional carrier — large narrowbodies open up"
        case .national: "Widebodies, and capability programmes open"
        case .international: "The whole catalogue; the world is the market"
        case .empire: "A network other airlines plan around"
        }
    }

    /// A glyph per era, so the campaign header reads as a chapter rather than
    /// as a label.
    static func eraIcon(_ era: Era) -> String {
        switch era {
        case .startup: "leaf.fill"
        case .regional: "map.fill"
        case .national: "building.columns.fill"
        case .international: "globe.europe.africa.fill"
        case .empire: "crown.fill"
        }
    }

    /// A mission, named the way both the commitments card and the campaign
    /// log need it, so the same mission never has two names.
    static func missionTitle(_ kind: MissionKind) -> String {
        switch kind {
        case .boomRush(let region, let target):
            "Carry \(Format.count(target)) passengers in \(Vocab.region(region))"
        case .flightContract(let target):
            "Complete \(Format.count(target)) flights"
        case .passengerContract(let target):
            "Carry \(Format.count(target)) passengers across your network"
        }
    }

    static func capability(_ code: CapabilityCode) -> String {
        switch code {
        case .efficientTurnarounds: "Efficient turnarounds"
        case .fuelHedging: "Fuel hedging"
        case .networkOpsCenter: "Network operations centre"
        case .groundExperience: "Ground experience"
        }
    }

    /// What the program changes about the way the game plays — the reason it
    /// is a capability and not a percentage.
    static func capabilityDetail(_ code: CapabilityCode) -> String {
        switch code {
        case .efficientTurnarounds:
            "Turnarounds run 15% faster, so more rotations fit into a day on every route you fly."
        case .fuelHedging:
            "Fuel bills cap near the base price. A fuel shock stops being a threat to the whole airline."
        case .networkOpsCenter:
            "Disruptions are 20% less likely to spread, so one late aircraft stops ruining its own day."
        case .groundExperience:
            "Service reputation aims eight points higher, which is what premium fares need to hold."
        }
    }

    static func capabilityIcon(_ code: CapabilityCode) -> String {
        switch code {
        case .efficientTurnarounds: "timer"
        case .fuelHedging: "fuelpump"
        case .networkOpsCenter: "antenna.radiowaves.left.and.right"
        case .groundExperience: "sparkles"
        }
    }

    /// A logged campaign moment, named and explained. One entry in the record
    /// reads the same wherever it appears.
    static func momentIcon(_ kind: ProgressionMoment.Kind) -> String {
        switch kind {
        case .eraAdvanced: "flag.checkered"
        case .milestone: "star.fill"
        case .achievement: "rosette"
        case .capability(let code): capabilityIcon(code)
        case .mission: "target"
        case .facilityOpened: "building.2.fill"
        case .hubStatus: "flag.fill"
        }
    }

    static func momentTitle(_ kind: ProgressionMoment.Kind) -> String {
        switch kind {
        // `Self.` because the bound value shadows the `era(_:)` helper.
        case .eraAdvanced(let era): "Reached the \(Self.era(era)) era"
        case .milestone(let code): milestone(code)
        case .achievement(let code): achievement(code)
        case .capability(let code): capability(code)
        case .mission(let mission, _): missionTitle(mission)
        case .facilityOpened(let airport, let service, let level):
            "\(HubFacilityKind(service: service).buildingName(level)) opened at \(airport.raw)"
        case .hubStatus(let airport, let status): "\(airport.raw) became a \(status.title.lowercased())"
        }
    }

    static func momentDetail(_ kind: ProgressionMoment.Kind) -> String {
        switch kind {
        case .eraAdvanced(let era): eraDetail(era)
        case .milestone(let code): milestoneDetail(code)
        case .achievement(let code): achievementDetail(code)
        case .capability(let code): "Programme complete. \(capabilityDetail(code))"
        case .mission(_, let reward): "Completed and paid \(Format.money(reward))."
        case .facilityOpened(_, let service, let level):
            AirportServiceReadModel.describe(service, level: level, tuning: .standard).effect + "."
        case .hubStatus(_, let status): hubStatusDetail(status)
        }
    }

    static func hubStatusDetail(_ status: HubStatus) -> String {
        switch status {
        case .station: "You fly here."
        case .base: "A base of your airline: aircraft and buildings of your own."
        case .mainBase: "Your main base: your own hangar and crews."
        case .hub: "Your hub: travellers change planes here between your routes."
        }
    }

    /// Era-gate requirements, named for the player.
    static func requirement(_ kind: EraRequirementKind) -> String {
        switch kind {
        case .profitableRoutes: "Routes that made money last month"
        case .ownsAircraft: "An aircraft you own outright"
        case .trailingProfitPositive: "Profitable over the last twelve months"
        case .destinations: "Airports served"
        case .reputation: "Reputation"
        case .fleetSize: "Aircraft in the fleet"
        case .worldRegions: "World regions you fly in"
        }
    }

    /// A requirement's standing, formatted the way its kind wants to be read.
    static func requirementValue(_ requirement: EraRequirement) -> String {
        switch requirement.kind {
        case .ownsAircraft, .trailingProfitPositive:
            return requirement.isMet ? "Yes" : "Not yet"
        case .reputation:
            return "\(Format.percent(requirement.current)) of \(Format.percent(requirement.target))"
        case .profitableRoutes, .destinations, .fleetSize, .worldRegions:
            return "\(Int(requirement.current)) of \(Int(requirement.target))"
        }
    }

    /// Milestones and achievements are stable string codes in Core. Unknown
    /// codes fall back to a de-camel-cased form rather than showing nothing,
    /// so a future milestone is merely unpolished instead of broken.
    static func milestone(_ code: String) -> String {
        switch code {
        case "firstFlight": "First flight"
        case "firstOwnedAircraft": "First aircraft of your own"
        case "firstProfitableMonth": "First profitable month"
        case "firstMillionMonth": "First million-dollar month"
        case "firstIntercontinental": "First intercontinental route"
        // The humanize fallback mangles codes with digits ("Passengers100k"),
        // and these four exist in ProgressionSystem today.
        case "passengers100k": "100,000 passengers"
        case "passengers1m": "One million passengers"
        case "destinations10": "Ten destinations"
        case "fleet10": "A fleet of ten"
        default: humanize(code)
        }
    }

    /// What a milestone *means*, for the celebration overlay. The generic
    /// "Milestone reached." said nothing at the one moment the game had the
    /// player's full attention; the first flight, in particular, is also the
    /// first ticket money — the loop's proof — and the overlay is where that
    /// gets said (GAME_EXPERIENCE_PRIORITY.md, game-feel #1).
    static func milestoneDetail(_ code: String) -> String {
        switch code {
        case "firstFlight":
            "Your first flight has landed — the first ticket revenue is in the bank."
        case "firstOwnedAircraft":
            "Bought outright. No lessor, no monthly bill."
        case "firstProfitableMonth":
            "The airline made more than it spent this month."
        case "firstMillionMonth":
            "A seven-figure month. The machine works."
        case "firstIntercontinental":
            "Your network now crosses an ocean."
        case "passengers100k":
            "One hundred thousand passengers flown."
        case "passengers1m":
            "One million passengers flown."
        case "destinations10":
            "Ten destinations on the map."
        case "fleet10":
            "Ten aircraft in the fleet."
        default: "Milestone reached."
        }
    }

    static func achievement(_ code: String) -> String {
        switch code {
        case "valueLegend": "Value legend"
        case "purist": "Single-family purist"
        case "debtFree": "Debt free"
        case "weatherProof": "Weatherproof"
        default: humanize(code)
        }
    }

    static func achievementDetail(_ code: String) -> String {
        switch code {
        case "valueLegend": "Held an outstanding value reputation for a full season"
        case "purist": "Built the whole fleet from one manufacturer"
        case "debtFree": "Ran a real airline with no debt at all"
        case "weatherProof": "Kept completion above 97% across hundreds of flights"
        default: "Unlocked"
        }
    }

    /// `firstProfitableMonth` → "First profitable month". The fallback for a
    /// code this file has not been taught yet.
    static func humanize(_ code: String) -> String {
        var out = ""
        for (index, character) in code.enumerated() {
            if index == 0 {
                out.append(Character(character.uppercased()))
            } else if character.isUppercase {
                out.append(" ")
                out.append(Character(character.lowercased()))
            } else {
                out.append(character)
            }
        }
        return out
    }

    // MARK: - Events

    static func worldEvent(_ kind: WorldEventKind, state: GameState? = nil) -> String {
        switch kind {
        case .fuelShock:
            return "Fuel market shock"
        case .storm(let where_):
            return "Severe weather over \(Vocab.region(where_))"
        case .airportClosure(let airport):
            return "\(airport.raw) closed"
        case .tourismBoom(let where_):
            return "Tourism boom in \(Vocab.region(where_))"
        case .strike(let airline):
            return "Crew strike at \(Vocab.airlineName(airline, state: state))"
        }
    }

    /// What the event is doing to the airline, in one clause.
    static func worldEventEffect(_ kind: WorldEventKind) -> String {
        switch kind {
        case .fuelShock: "Fuel costs more on every flight you operate."
        case .storm: "Flights through the region are delayed and cancelled more often."
        case .airportClosure: "Nothing can operate here until it reopens."
        case .tourismBoom: "Leisure demand into and out of the region is up."
        case .strike: "That airline's flights are disrupted."
        }
    }

    static func worldEventIcon(_ kind: WorldEventKind) -> String {
        switch kind {
        case .fuelShock: "fuelpump.fill"
        case .storm: "cloud.bolt.rain.fill"
        case .airportClosure: "xmark.octagon.fill"
        case .tourismBoom: "sun.max.fill"
        case .strike: "person.2.slash.fill"
        }
    }

    /// An airline's actual name where the model has only an id. Falls back to
    /// something readable rather than printing the raw identifier.
    static func airlineName(_ id: AirlineID, state: GameState?) -> String {
        state?.airlines[id]?.name ?? "a rival airline"
    }
}

// MARK: - Route verdicts

extension Vocab {
    /// A route's economics as one sentence (MASTER PROMPT 4 §13).
    ///
    /// The standing and the drivers are decided in Core, from the route's own
    /// recorded figures; this only chooses words for them. That split is the
    /// point — the claim is testable on Linux, and the phrasing can be
    /// rewritten without anyone re-deriving what causes what.
    ///
    /// Nil when Core declined to attribute a cause. A screen that always shows
    /// a reason trains the player to ignore reasons.
    static func routeVerdict(_ verdict: RouteVerdict) -> String? {
        switch verdict.standing {
        case .idle:
            return "No aircraft assigned, so this route is not flying."
        case .tooEarly:
            return "Too new to judge — the first flights have not landed yet."
        case .earning, .losing:
            guard let primary = verdict.primary else {
                // Losing with nothing out of the ordinary is a real state and
                // deserves an honest answer rather than an invented culprit.
                return verdict.standing == .losing
                    ? "Losing money, with no single cause standing out."
                    : nil
            }
            let lead = verdict.standing == .earning ? "Earning" : "Losing money"
            let because = driver(primary)
            guard let second = verdict.secondary else {
                return "\(lead) — \(because)."
            }
            return "\(lead) — \(because), and \(driver(second))."
        }
    }

    /// One driver as a clause, to be read after "Earning" or "Losing money".
    ///
    /// Each clause states a figure and no judgement, because the lead word
    /// already carries the polarity. That is why `.loadFactor` and
    /// `.strongDemand` produce the same words: 80% full is 80% full, and
    /// whether it reads as the cause of a profit or of a loss is settled by
    /// the sentence it lands in, not by this function. Core decided which
    /// driver dominates (`RouteVerdict`); this only chooses the wording, so
    /// the phrasing can be rewritten without anyone re-deriving what causes
    /// what.
    private static func driver(_ driver: RouteVerdict.Driver) -> String {
        switch driver {
        case .loadFactor(let value):
            return "aircraft are flying \(Format.percent(value)) full"
        case .fareBelowMarket(let position):
            return "the fare is \(Format.percent(1 - position)) below the market"
        case .fareAboveMarket(let position):
            return "the fare is \(Format.percent(position - 1)) above the market"
        case .fees(let share):
            return "airport fees take \(Format.percent(share)) of the revenue"
        case .fuel(let share):
            return "fuel takes \(Format.percent(share)) of the revenue"
        case .cancellations(let rate):
            return "only \(Format.percent(rate)) of flights are completing"
        case .strongDemand(let value):
            return "aircraft are flying \(Format.percent(value)) full"
        }
    }
}

extension Vocab {
    /// The reason behind the fee line: what each end charges a flight of
    /// this aircraft's size, and what each passenger pays to land. Stated
    /// as the charges, not as a judgement (AE-040, Phase 13).
    static func feeTerms(_ terms: FeeTerms, origin: String, destination: String) -> String {
        let low = min(terms.originPassenger, terms.destinationPassenger)
        let high = max(terms.originPassenger, terms.destinationPassenger)
        let perPassenger = low == high
            ? "\(Format.money(low)) per passenger"
            : "\(Format.money(low))–\(Format.money(high)) per passenger"
        return "Each flight pays \(Format.money(terms.originMovement)) at \(origin) and \(Format.money(terms.destinationMovement)) at \(destination) for a \(terms.seats)-seat aircraft, plus \(perPassenger) landed."
    }

    /// A world event's severity as a word (MASTER PROMPT 4 §16).
    ///
    /// `WorldEvent.severity` is 0…1 "within the kind's semantics" — so it is
    /// not comparable across kinds, and rendering it as a percentage would
    /// invite exactly the comparison it cannot support ("this storm is 70%,
    /// that strike is 40%, so the storm is worse"). Bands say what a player
    /// can actually use: how hard this one is going to bite.
    /// Why a flight is probably late, in one phrase.
    ///
    /// Hedged on purpose: `MapModel.DelayContext` is derived from conditions
    /// that are true now rather than from a recorded cause, and the words
    /// have to carry that. "Storm over Northern Europe" is a fact about the
    /// world; "delayed by a storm" would be a claim about this flight that
    /// the simulation never made.
    static func delayContext(_ context: MapModel.DelayContext) -> String {
        switch context {
        case .airportClosed(let code):
            return "\(code.raw) is closed"
        case .storm(let area, let value):
            // Bound to different names than the functions they call: a local
            // `severity` shadows `Vocab.severity` and the call stops being a
            // call.
            return "\(severity(value)) storm over \(region(area))"
        }
    }

    static func severity(_ value: Double) -> String {
        switch value {
        case ..<0.34: "Mild"
        case ..<0.67: "Moderate"
        default: "Severe"
        }
    }

    /// The colour for a severity band. Never the only carrier — the word is
    /// always shown beside it.
    static func severityColor(_ value: Double) -> Color {
        switch value {
        case ..<0.34: AETheme.mutedText
        case ..<0.67: AETheme.caution
        default: AETheme.negative
        }
    }
}

extension Vocab {
    /// Why an aircraft cannot take a route (MASTER PROMPT 5 §23).
    ///
    /// Core's `AssignmentCandidate.Blocker` decides; this only chooses words.
    /// Each reads as a fact about *this* pairing rather than a refusal, because
    /// it is shown beside a disabled row the player has not tapped yet — "you
    /// cannot do that" is the wrong tense for something nobody has tried.
    ///
    /// `startYear` turns the delivery `SimTime` into a date. A caller without
    /// it still says where the date is, rather than a bare "Not delivered
    /// yet" that left the player to wonder for how long.
    static func blocker(_ blocker: AssignmentCandidate.Blocker,
                        startYear: Int? = nil) -> String {
        switch blocker {
        case .notDelivered(let deliveryAt):
            guard let startYear else {
                return "Not delivered yet — see Fleet for the date"
            }
            let date = GameCalendar.date(at: deliveryAt, startYear: startYear)
            return "Not delivered yet — arrives \(Format.longDate(date))"
        case .alreadyAssigned:
            return "Already on a route"
        case .beyondRange(let rangeKm, let distanceKm):
            // The shortfall, not the two figures. "1,600 km range, 4,452 km
            // route" makes the reader do the subtraction; "2,852 km short"
            // is the same fact already used.
            return "\(Format.grouped(Int64(distanceKm - rangeKm))) km beyond its range"
        case .parkedOutOfReach(let airport, let nearerEndKm, _):
            // The route itself is in range, so a shortfall would mislead:
            // what stops it is where it stands. Naming the airport tells the
            // player what to fix — fly it nearer first — and the distance
            // says how far off it is.
            return "Parked at \(airport.raw), \(Format.grouped(Int64(nearerEndKm))) km from the nearer end — beyond its range"
        case .runwayTooSmall(let airport, _, _):
            return "\(airport.raw) cannot take this aircraft"
        case .rotationTooLong(let roundTripMinutes, let maxDays):
            // It reaches, so "beyond range" would be false: it just could
            // not come home inside the longest rotation the schedule plans.
            // The duration is the fact a player can weigh against a faster
            // aeroplane.
            return "\(Format.duration(minutes: roundTripMinutes)) round trip — too slow for a \(maxDays)-day rotation"
        }
    }

    /// What is worth knowing about an assignment Core would allow.
    ///
    /// Nil when Core had nothing to say — which is most of the time, and is
    /// the point. A picker where every row carries a caption ranks nothing.
    static func assignmentNote(_ note: AssignmentCandidate.Note?) -> String? {
        switch note {
        case nil:
            return nil
        case .inMaintenance:
            return "In a maintenance check — it can be assigned now and will fly when the check finishes"
        case .tightRange(let marginKm):
            return "Only \(Format.grouped(Int64(marginKm))) km of range to spare"
        case .longHaul(let days):
            return days <= 1
                ? "Long haul — one round trip a day, home overnight"
                : "Long haul — one round trip every \(Format.days(days)), home overnight"
        case .seatsShortOfDemand(let seats, let demand):
            return "\(Format.grouped(Int64(seats))) seats a day against \(Format.grouped(Int64(demand))) passengers wanting to fly"
        case .seatsAboveDemand(let seats, let demand):
            return "\(Format.grouped(Int64(seats))) seats a day for \(Format.grouped(Int64(demand))) passengers — it would fly light"
        case .strongMatch:
            return "Good fit for this route"
        }
    }

    /// The tint for a note. Never the only carrier: the sentence above always
    /// says the same thing in words.
    static func assignmentNoteColor(_ note: AssignmentCandidate.Note?) -> Color {
        switch note {
        case nil: AETheme.mutedText
        case .strongMatch: AETheme.positive
        case .inMaintenance, .tightRange, .seatsAboveDemand: AETheme.caution
        case .seatsShortOfDemand, .longHaul: AETheme.mutedText
        }
    }
}

extension Vocab {
    /// What an aircraft type is bought to do (MASTER PROMPT 5 §10).
    ///
    /// `Vocab.category` gives the taxonomy ("Regional jet"); this gives the
    /// use. A new player reading "Regional jet · 88 seats · 2,750 km" has to
    /// already know the industry to turn that into a decision.
    static func role(_ role: AircraftRole) -> String {
        switch role {
        case .shortFieldRegional: "Short-field regional"
        case .regionalConnector: "Regional connector"
        case .shortHaulWorkhorse: "Short-haul workhorse"
        case .highCapacityNarrowbody: "High-capacity narrowbody"
        case .longHaulWidebody: "Long-haul widebody"
        case .flagshipLongHaul: "Flagship long-haul"
        }
    }

    /// One sentence on what the role is good for, and what it costs you.
    ///
    /// Every line names a genuine trade rather than selling the aeroplane.
    /// The regional entries say the quiet part — small aircraft are not cheap
    /// aircraft, they are expensive per passenger and you buy them for reach,
    /// not for economy (see `SeatEfficiencyBand`).
    static func roleDetail(_ role: AircraftRole) -> String {
        switch role {
        case .shortFieldRegional:
            "Reaches small airports nothing else can use. Costs the most fuel per passenger of anything you can buy."
        case .regionalConnector:
            "Jet speed on thin routes that would leave a narrowbody half empty — and the thirstiest per seat in the catalogue."
        case .shortHaulWorkhorse:
            "Dense short and medium routes. The best fuel per passenger in the game, which is why airlines are built on these."
        case .highCapacityNarrowbody:
            "The same routes with more seats, for when demand has outgrown a narrowbody."
        case .longHaulWidebody:
            "Intercontinental reach, at a fuel cost per seat between a narrowbody and a regional jet."
        case .flagshipLongHaul:
            "The most seats and the most range you can field. Only pays on dense long routes."
        }
    }

    /// Fuel per passenger, as a band rather than a ratio.
    static func seatEfficiency(_ band: SeatEfficiencyBand) -> String {
        switch band {
        case .best: "Excellent fuel per seat"
        case .strong: "Good fuel per seat"
        case .moderate: "Average fuel per seat"
        case .thirsty: "Thirsty per seat"
        }
    }

    /// The tint for an efficiency band. The words above always accompany it.
    static func seatEfficiencyColor(_ band: SeatEfficiencyBand) -> Color {
        switch band {
        case .best: AETheme.positive
        case .strong: AETheme.positive.opacity(0.8)
        case .moderate: AETheme.mutedText
        case .thirsty: AETheme.caution
        }
    }
}

extension Vocab {
    /// Fleet filter labels (MASTER PROMPT 5 §17).
    ///
    /// "Idle" is the load-bearing one: it means airworthy, unassigned and
    /// costing money — not "in a check" and not "still on order", neither of
    /// which the player can do anything about today. Lumping those in is what
    /// turns an idle count from a to-do list into a number.
    static func fleetStatus(_ status: FleetFilter.Status) -> String {
        switch status {
        case .all: "All"
        case .assigned: "Assigned"
        case .idle: "Idle"
        case .inMaintenance: "In check"
        case .onOrder: "On order"
        }
    }

    static func fleetOwnership(_ ownership: FleetFilter.Ownership) -> String {
        switch ownership {
        case .all: "All"
        case .owned: "Owned"
        case .leased: "Leased"
        }
    }

    /// The health board's issues, named. These are the *actionable* ones only:
    /// "in check" and "on order" are availability, and the board says those
    /// with a date instead of an issue.
    static func fleetIssue(_ issue: FleetBoard.Issue) -> String {
        switch issue {
        case .idle: "Idle"
        case .lowCondition: "Condition"
        case .wornReliability: "Reliability"
        case .leaseEnding: "Lease"
        }
    }

    static func fleetIssueIcon(_ issue: FleetBoard.Issue) -> String {
        switch issue {
        case .idle: "pause.circle.fill"
        case .lowCondition: "wrench.and.screwdriver.fill"
        case .wornReliability: "bolt.slash.fill"
        case .leaseEnding: "calendar.badge.exclamationmark"
        }
    }

    /// A short, number-carrying chip for one issue, so two rows can be
    /// compared rather than just read.
    static func fleetIssueDetail(_ issue: FleetBoard.Issue, row: FleetBoard.Row) -> String {
        switch issue {
        case .idle:
            return "no route"
        case .lowCondition:
            return Format.percent(row.card.condition)
        case .wornReliability:
            return Format.percent(row.card.reliability)
        case .leaseEnding:
            return "\(row.leaseMonthsRemaining ?? 0)mo left"
        }
    }

    /// An airport, said the way people say airports: "Sjövik (Stockholm)" —
    /// the field's own name first, the city it serves in brackets, the way a
    /// traveller says "Arlanda" and clarifies with "(Stockholm)".
    ///
    /// The catalog names airports "City Fieldname" ("Stockholm Sjövik"), so
    /// the leading city is stripped rather than repeated. An airport whose
    /// name does not follow that shape keeps its full name; one with no
    /// distinct field name is just its city.
    static func airportDisplay(name: String, city: String) -> String {
        var field = name
        if !city.isEmpty, name.hasPrefix(city),
           name.count > city.count {
            field = String(name.dropFirst(city.count))
                .trimmingCharacters(in: .whitespaces)
        }
        if field.isEmpty || field == city { return city }
        if city.isEmpty { return field }
        return "\(field) (\(city))"
    }

    static func airportDisplay(_ spec: AirportSpec) -> String {
        airportDisplay(name: spec.name, city: spec.city)
    }
}

// MARK: - Competition (AE-037)

extension Vocab {
    /// A city pair the way the game names it everywhere else: codes.
    static func pair(_ origin: AirportCode, _ destination: AirportCode) -> String {
        "\(origin.raw)–\(destination.raw)"
    }

    /// Where the player stands on one contested pair, in one sentence. Core
    /// decided the standing and the edge (`MarketCompetition`) from the demand
    /// engine's own split; this only chooses the words.
    static func standing(_ model: MarketCompetition) -> String? {
        switch model.standing {
        case .alone:
            return nil
        case .tooEarly:
            return "Contested — the market has not split a day between you yet."
        case .leading, .even, .trailing:
            // `Int(1 / even)` below would trap on 0, NaN, infinity or a share
            // so small its inverse overflows. Core always
            // builds the even share as 1/carriers today, so this is a guard,
            // not a fix for a live crash (DS-11).
            guard let share = model.playerShareToday, let even = model.evenShare,
                  even > 0, even.isFinite, (1 / even).isFinite, 1 / even < 10_000 else {
                return nil
            }
            let carriers = Int((1 / even).rounded())
            let lead: String
            switch model.standing {
            case .leading: lead = "You lead this market"
            case .trailing: lead = "You are losing this market"
            default: lead = "An even fight"
            }
            let split = "\(Format.percent(share)) of today's passengers against \(carriers - 1) rival\(carriers == 2 ? "" : "s")"
            guard let edge = model.edge else { return "\(lead) — \(split)." }
            return "\(lead) — \(split), \(edgeClause(edge))."
        }
    }

    /// The single attractiveness term that separates the player from the
    /// strongest rival, for a compact comparison row. Nil when nothing
    /// dominates — a screen is never handed a reason that is not one.
    static func edge(_ model: MarketCompetition) -> String? {
        guard let edge = model.edge else { return nil }
        return edgeClause(edge)
    }

    /// The term that separates the player from the strongest rival, read
    /// after the standing.
    static func edgeClause(_ edge: MarketCompetition.Edge) -> String {
        switch edge {
        case .fare(let ahead):
            return ahead ? "mostly because your fare is lower"
                         : "mostly because their fare is lower"
        case .schedule(let ahead):
            return ahead ? "mostly because you fly more often"
                         : "mostly because they fly more often"
        case .reputation(let ahead):
            return ahead ? "mostly on reputation" : "mostly because their reputation is stronger"
        case .comfort(let ahead):
            return ahead ? "mostly on cabin comfort" : "mostly because their cabin is more comfortable"
        case .operations(let ahead):
            return ahead ? "mostly because you run on time" : "mostly because they run on time"
        }
    }

    /// The one control on the route screen that answers the edge — the
    /// player's response, named rather than implied. Nil when the player
    /// is ahead or nothing dominates.
    static func competitiveResponse(_ model: MarketCompetition) -> String? {
        guard model.standing == .trailing || model.standing == .even,
              let edge = model.edge, !edge.playerAhead else { return nil }
        switch edge {
        case .fare:
            // Measured on Munich–Istanbul (AE-039, `MunichHorizonTests`): a
            // tenth off the fare took the share from 35% to 40% and the
            // route's month from $2.0M to $1.7M; one more rotation on the
            // aircraft already there took it to 38% and $2.2M. Both are
            // answers; they buy different things (BUG-049).
            return model.spareRotationsToday > 0
                ? "They are cheaper. Another rotation keeps the money; matching the fare keeps the share."
                : "Answer with the fare below, or accept a smaller share at a better price."
        case .schedule:
            // Measured (AE-038): a lone narrowbody on New York–Chicago had a
            // third rotation in it, and taking it was worth half again the
            // route's profit — the old line said it needed another aircraft.
            return model.spareRotationsToday > 0
                ? "Answer with frequency: your aircraft on this route can fly \(model.spareRotationsToday == 1 ? "one more rotation" : "\(model.spareRotationsToday) more rotations") today."
                : "Answer with frequency: another rotation needs another aircraft on this route."
        case .reputation:
            return "Reputation moves in weeks — on-time flying and service, not this route alone."
        case .comfort:
            return "A newer cabin on this route would close the gap; a fare cut is the faster lever."
        case .operations:
            return "Cancellations and delays on this route are costing passengers — check its aircraft."
        }
    }

    /// One rival's move, as a line of news.
    static func move(_ move: RivalMove) -> String {
        let pair = pair(move.origin, move.destination)
        let when = move.daysAgo == 0 ? "today"
            : move.daysAgo == 1 ? "yesterday" : "\(move.daysAgo) days ago"
        switch (move.kind, move.relevance) {
        case (.entered, .onPlayerMarket):
            return "\(move.name) entered your \(pair) market \(when)."
        case (.left, .onPlayerMarket):
            return move.airlineCollapsed
                ? "\(move.name) collapsed — \(pair) is yours again (\(when))."
                : "\(move.name) pulled out of \(pair) \(when) — the market is yours again."
        case (.entered, .beforePlayerJoined):
            // The rival was there first: run 121 read "entered your
            // LHR–BER market 21 days ago" over a pair the player had
            // walked into three weeks later (BUG-050).
            return "\(move.name) was already flying \(pair) when you opened it (\(when))."
        case (.left, .beforePlayerJoined):
            return "\(move.name) dropped \(pair) \(when), before you opened it."
        case (.entered, .atPlayerAirport):
            return "\(move.name) opened \(pair) \(when) — an airport you serve."
        case (.left, .atPlayerAirport):
            return "\(move.name) dropped \(pair) \(when)."
        }
    }

    /// Home's one competitive fact. Nil when the world has nothing to say.
    static func headline(_ headline: CompetitionSummary.Headline) -> String {
        switch headline {
        case .rivalEnteredYourMarket(let move), .rivalLeftYourMarket(let move):
            return self.move(move)
        case .trailing(let routes, let contested):
            return routes == 1
                ? "You are losing 1 of your \(contested) contested route\(contested == 1 ? "" : "s") — see why."
                : "You are losing \(routes) of your \(contested) contested routes — see why."
        case .rivalExpanding(let rival):
            let added = rival.marketsEnteredRecently == 1
                ? "a route" : "\(rival.marketsEnteredRecently) routes"
            return "\(rival.name) added \(added) this month, \(rival.sharedAirports == 1 ? "at an airport you serve" : "at airports you serve")."
        case .fighting(let contested):
            return contested == 1
                ? "One of your routes is contested — an even fight so far."
                : "\(contested) of your routes are contested — holding your own on each."
        case .leading(let contested):
            return contested == 1
                ? "You lead your one contested market."
                : "You lead on all \(contested) of your contested markets."
        }
    }

    // MARK: Onboarding

    /// The five first-session steps, named the same way wherever they appear.
    ///
    /// AE-048 put the next step on the map home *and* left the full checklist
    /// in the briefing, which is two surfaces reading from one model — so the
    /// words live here rather than in whichever view was written first. A
    /// checklist that says "Get an aircraft" and a map that says "Buy a plane"
    /// are two different games to a player being taught one.
    static func onboardingStep(_ step: OnboardingModel.Step) -> String {
        switch step {
        case .acquireAircraft: "Get an aircraft"
        case .openRoute: "Open your first route"
        case .assignAircraft: "Put the aircraft on the route"
        case .watchFirstFlight: "Start your first flight"
        case .earnFirstRevenue: "Earn your first ticket revenue"
        }
    }

    /// What the step asks the player to do next.
    ///
    /// Written for a surface that can *act*, because the map's row can: each
    /// of these is a control there, so the line says what pressing it does
    /// rather than naming a tab to go and find (BUG-059's rule). It has to
    /// stay readable as plain status on the briefing's checklist too, which
    /// is why none of them says "press this".
    static func onboardingHint(_ step: OnboardingModel.Step) -> String {
        switch step {
        case .acquireAircraft:
            "Open the aircraft market — leasing keeps cash free early on."
        case .openRoute:
            "Pick one of the strongest markets from your home airport."
        case .assignAircraft:
            "Open the route, then assign the aircraft parked at its origin."
        case .watchFirstFlight:
            "Schedules start at midnight. Advance a day to skip the wait, then run at 1x."
        case .earnFirstRevenue:
            "Revenue posts as flights land. The operations feed records each one."
        }
    }

    /// The step's icon, for the row that offers to do it.
    static func onboardingIcon(_ step: OnboardingModel.Step) -> String {
        switch step {
        case .acquireAircraft: "airplane.circle"
        case .openRoute: "point.topleft.down.to.point.bottomright.curvepath"
        case .assignAircraft: "arrow.triangle.branch"
        case .watchFirstFlight: "play.circle"
        case .earnFirstRevenue: "banknote"
        }
    }

    // MARK: - The briefing's alerts

    static func briefingAlertIcon(_ kind: BriefingModel.Alert.Kind) -> String {
        switch kind {
        case .insolvency: "exclamationmark.octagon.fill"
        case .idleAircraft: "pause.circle.fill"
        case .groundedRoutes: "airplane"
        case .losingRoutes: "chart.line.downtrend.xyaxis"
        }
    }

    static func briefingAlertTitle(_ kind: BriefingModel.Alert.Kind) -> String {
        switch kind {
        case .insolvency(let days, _):
            guard let days else { return "The airline is overdrawn" }
            // `0` is "due at the very next daily tick" (SolvencyModel), so
            // it must not read as a countdown that has time left in it.
            switch days {
            case ...0: return "Administration today"
            case 1: return "Administration tomorrow"
            default: return "Administration in \(days) days"
            }
        case .idleAircraft(let count):
            return count == 1 ? "One aircraft is idle"
                              : "\(count) aircraft are idle"
        case .groundedRoutes(let count):
            return count == 1 ? "One route has no aircraft"
                              : "\(count) routes have no aircraft"
        case .losingRoutes(let count):
            return count == 1 ? "One route is losing money"
                              : "\(count) routes are losing money"
        }
    }

    /// Why it matters — the reason, not the instruction. A recommendation
    /// that only restates the number teaches the player nothing.
    static func briefingAlertDetail(_ kind: BriefingModel.Alert.Kind) -> String {
        switch kind {
        case .insolvency(_, let fatal):
            return fatal
                ? "A second failure ends the campaign. Sell what you can and cut what loses money."
                : "Restructuring is coming. Selling an idle aircraft or closing a losing route buys time."
        case .idleAircraft:
            return "Parked costs the same as flying and earns nothing. Give it a route."
        case .groundedRoutes:
            return "An open route with nothing on it earns nothing and holds its slots."
        case .losingRoutes:
            return "Fares, frequency or the aircraft — the routes board shows which."
        }
    }
}

// MARK: - Administration

extension Vocab {
    /// What administration does to the fleet, said once. `SolvencySystem`
    /// returns idle leases, fire-sells idle owned aircraft, then strips
    /// aircraft off routes weakest-first until the balance is back at zero
    /// (EconomySystem `administer`). The copy used to say only idle aircraft
    /// went, which told a player their flying fleet was safe when it was not
    /// (MGMT-04). Both surfaces that describe it read from here.
    static let administrationConsequence =
        "Administration returns leases and fire-sells aircraft, idle ones first and then those on your weakest routes, and scars your reputation."

    /// The feed line for the player's own administration.
    static let administrationFeedLine =
        "Your airline has entered administration — aircraft were sold or returned to pay creditors"
}
