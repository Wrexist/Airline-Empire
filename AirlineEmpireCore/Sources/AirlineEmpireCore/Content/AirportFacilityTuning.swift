/// Prices, build times and effects of the buildings an airline puts up at a
/// station (docs/HUB_PROGRESSION_PLAN.md §4). Every field after the first six
/// is optional in content, so older bundles load with the defaults.
public struct AirportFacilityTuning: Equatable, Codable, Sendable {
    /// Lounge and ground services: per level.
    public let loungeInstallation: Money
    public let groundInstallation: Money
    public let loungeMonthly: Money
    public let groundMonthly: Money
    public let loungeComfortPerLevel: Double
    /// The most lounges add to the comfort reputation target (plan §9.7).
    /// Each measured aircraft counts its route's `Airline.loungeComfort`,
    /// seat-weighted like the cabins; this caps the sum, so a network of
    /// flagship lounges is a small lift, never a substitute for good cabins.
    public let loungeComfortReputationCap: Double
    public let groundRiskReductionPerLevel: Double
    /// Game days to build each level.
    public let loungeBuildDays: [Int]
    public let groundBuildDays: [Int]

    /// Maintenance hangar, by level: price of the level, upkeep at it, days to
    /// build it, check length for aircraft flying through, check cost factor.
    public let hangarInstallation: [Money]
    public let hangarMonthly: [Money]
    public let hangarBuildDays: [Int]
    public let hangarCheckDays: [Int]
    public let hangarCheckCostFactor: [Double]

    /// Crew base: the operating day on routes from it starts this much
    /// earlier and runs this much longer, and crews there cost less.
    public let crewBaseInstallation: Money
    public let crewBaseMonthly: Money
    public let crewBaseBuildDays: Int
    public let crewBaseEarlierStartMinutes: Int64
    public let crewBaseExtraMinutes: Int64
    public let crewBaseCrewCostFactor: Double

    /// Dedicated pier, by level: price of the level, upkeep at it, days to
    /// build it, movements a day reserved for the airline beyond the shared
    /// slot pool, and the factor on its turnaround here.
    public let pierInstallation: [Money]
    public let pierMonthly: [Money]
    public let pierBuildDays: [Int]
    public let pierReservedSlots: [Int]
    public let pierTurnaroundFactor: [Double]
    /// Transfer centre (National era, one level): designates the airport a
    /// hub, and unserved demand between two of the airline's spokes connects
    /// through it (`ConnectingDemandSystem`). The connection rules:
    /// - a connection works when the onward flight leaves between
    ///   `transferMinimumConnectMinutes` and `transferMaximumLayoverMinutes`
    ///   after the inbound one lands;
    /// - the through fare is the two legs' fares less
    ///   `transferThroughFareDiscount`, split between the legs by distance;
    /// - a change of planes is worth `transferConnectionQuality` of a nonstop,
    ///   and a wait at the far end of the window costs up to
    ///   `transferLayoverPenalty` more of it;
    /// - nobody connects the long way round: the two legs together fly at
    ///   most `transferMaximumDetour` times the direct distance;
    /// - per hub, at most `transferSpokesPerHub` spokes and the
    ///   `transferMarketsPerHub` largest city pairs are considered, which
    ///   bounds the daily cost on any network.
    public let transferCentreInstallation: Money
    public let transferCentreMonthly: Money
    public let transferCentreBuildDays: Int
    public let transferMinimumConnectMinutes: Int64
    public let transferMaximumLayoverMinutes: Int64
    public let transferThroughFareDiscount: Double
    public let transferConnectionQuality: Double
    public let transferLayoverPenalty: Double
    public let transferMaximumDetour: Double
    public let transferSpokesPerHub: Int
    public let transferMarketsPerHub: Int

    // Priced for an 18–36 month payback at a typical hub (tasks/DECISIONS.md
    // D-017): the lounge at about eight routes, the hangar at about ten
    // aircraft flying through, the crew base on crew savings alone.
    public init(loungeInstallation: Money = .dollars(750_000), groundInstallation: Money = .dollars(500_000),
                loungeMonthly: Money = .dollars(15_000), groundMonthly: Money = .dollars(10_000),
                loungeComfortPerLevel: Double = 0.04, groundRiskReductionPerLevel: Double = 0.10,
                // At most +5 comfort points, which is at most +0.75 points of
                // the blended score (comfort weighs 15 %): a conservative
                // first step (tasks/DECISIONS.md D-018).
                loungeComfortReputationCap: Double = 0.05,
                loungeBuildDays: [Int] = [7, 14], groundBuildDays: [Int] = [7, 14],
                hangarInstallation: [Money] = [.dollars(2_500_000), .dollars(2_500_000)],
                hangarMonthly: [Money] = [.dollars(40_000), .dollars(70_000)],
                hangarBuildDays: [Int] = [30, 60], hangarCheckDays: [Int] = [2, 1],
                hangarCheckCostFactor: [Double] = [0.8, 0.65],
                crewBaseInstallation: Money = .dollars(2_500_000), crewBaseMonthly: Money = .dollars(60_000),
                crewBaseBuildDays: Int = 21, crewBaseEarlierStartMinutes: Int64 = 60,
                crewBaseExtraMinutes: Int64 = 120, crewBaseCrewCostFactor: Double = 0.9,
                // The plan's §4 figures (docs/HUB_PROGRESSION_PLAN.md).
                pierInstallation: [Money] = [.dollars(30_000_000), .dollars(45_000_000)],
                pierMonthly: [Money] = [.dollars(250_000), .dollars(350_000)],
                pierBuildDays: [Int] = [90, 120], pierReservedSlots: [Int] = [4, 8],
                pierTurnaroundFactor: [Double] = [0.8, 0.7],
                // The plan's figures (docs/HUB_PROGRESSION_PLAN.md §4 #6).
                transferCentreInstallation: Money = .dollars(25_000_000),
                transferCentreMonthly: Money = .dollars(200_000), transferCentreBuildDays: Int = 60,
                transferMinimumConnectMinutes: Int64 = 30, transferMaximumLayoverMinutes: Int64 = 300,
                // Measured (TransferCentreTests' balance runs): at 0.6 a
                // three-spoke hub paid back in 12.5 months and an uncontested
                // eight-spoke one in 8; at 0.25 they sit inside the plan's
                // 18–36 month bar, and a change of planes weighs about a
                // quarter of a nonstop, near classic QSI weights.
                transferThroughFareDiscount: Double = 0.2, transferConnectionQuality: Double = 0.25,
                transferLayoverPenalty: Double = 0.4, transferMaximumDetour: Double = 1.5,
                transferSpokesPerHub: Int = 48, transferMarketsPerHub: Int = 40) {
        self.loungeInstallation = loungeInstallation; self.groundInstallation = groundInstallation
        self.loungeMonthly = loungeMonthly; self.groundMonthly = groundMonthly
        self.loungeComfortPerLevel = loungeComfortPerLevel
        self.loungeComfortReputationCap = loungeComfortReputationCap
        self.groundRiskReductionPerLevel = groundRiskReductionPerLevel
        self.loungeBuildDays = loungeBuildDays; self.groundBuildDays = groundBuildDays
        self.hangarInstallation = hangarInstallation; self.hangarMonthly = hangarMonthly
        self.hangarBuildDays = hangarBuildDays; self.hangarCheckDays = hangarCheckDays
        self.hangarCheckCostFactor = hangarCheckCostFactor
        self.crewBaseInstallation = crewBaseInstallation; self.crewBaseMonthly = crewBaseMonthly
        self.crewBaseBuildDays = crewBaseBuildDays
        self.crewBaseEarlierStartMinutes = crewBaseEarlierStartMinutes
        self.crewBaseExtraMinutes = crewBaseExtraMinutes
        self.crewBaseCrewCostFactor = crewBaseCrewCostFactor
        self.pierInstallation = pierInstallation; self.pierMonthly = pierMonthly
        self.pierBuildDays = pierBuildDays; self.pierReservedSlots = pierReservedSlots
        self.pierTurnaroundFactor = pierTurnaroundFactor
        self.transferCentreInstallation = transferCentreInstallation
        self.transferCentreMonthly = transferCentreMonthly
        self.transferCentreBuildDays = transferCentreBuildDays
        self.transferMinimumConnectMinutes = transferMinimumConnectMinutes
        self.transferMaximumLayoverMinutes = transferMaximumLayoverMinutes
        self.transferThroughFareDiscount = transferThroughFareDiscount
        self.transferConnectionQuality = transferConnectionQuality
        self.transferLayoverPenalty = transferLayoverPenalty
        self.transferMaximumDetour = transferMaximumDetour
        self.transferSpokesPerHub = transferSpokesPerHub
        self.transferMarketsPerHub = transferMarketsPerHub
    }
    public static let standard = Self()

    private enum CodingKeys: String, CodingKey {
        case loungeInstallation, groundInstallation, loungeMonthly, groundMonthly
        case loungeComfortPerLevel, groundRiskReductionPerLevel, loungeBuildDays, groundBuildDays
        case loungeComfortReputationCap
        case hangarInstallation, hangarMonthly, hangarBuildDays, hangarCheckDays, hangarCheckCostFactor
        case crewBaseInstallation, crewBaseMonthly, crewBaseBuildDays, crewBaseEarlierStartMinutes
        case crewBaseExtraMinutes, crewBaseCrewCostFactor
        case pierInstallation, pierMonthly, pierBuildDays, pierReservedSlots, pierTurnaroundFactor
        case transferCentreInstallation, transferCentreMonthly, transferCentreBuildDays
        case transferMinimumConnectMinutes, transferMaximumLayoverMinutes, transferThroughFareDiscount
        case transferConnectionQuality, transferLayoverPenalty, transferMaximumDetour
        case transferSpokesPerHub, transferMarketsPerHub
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Self.standard
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T {
            try c.decodeIfPresent(T.self, forKey: key) ?? fallback
        }
        self.init(
            loungeInstallation: try value(.loungeInstallation, d.loungeInstallation),
            groundInstallation: try value(.groundInstallation, d.groundInstallation),
            loungeMonthly: try value(.loungeMonthly, d.loungeMonthly),
            groundMonthly: try value(.groundMonthly, d.groundMonthly),
            loungeComfortPerLevel: try value(.loungeComfortPerLevel, d.loungeComfortPerLevel),
            groundRiskReductionPerLevel: try value(.groundRiskReductionPerLevel, d.groundRiskReductionPerLevel),
            loungeComfortReputationCap: try value(.loungeComfortReputationCap, d.loungeComfortReputationCap),
            loungeBuildDays: try value(.loungeBuildDays, d.loungeBuildDays),
            groundBuildDays: try value(.groundBuildDays, d.groundBuildDays),
            hangarInstallation: try value(.hangarInstallation, d.hangarInstallation),
            hangarMonthly: try value(.hangarMonthly, d.hangarMonthly),
            hangarBuildDays: try value(.hangarBuildDays, d.hangarBuildDays),
            hangarCheckDays: try value(.hangarCheckDays, d.hangarCheckDays),
            hangarCheckCostFactor: try value(.hangarCheckCostFactor, d.hangarCheckCostFactor),
            crewBaseInstallation: try value(.crewBaseInstallation, d.crewBaseInstallation),
            crewBaseMonthly: try value(.crewBaseMonthly, d.crewBaseMonthly),
            crewBaseBuildDays: try value(.crewBaseBuildDays, d.crewBaseBuildDays),
            crewBaseEarlierStartMinutes: try value(.crewBaseEarlierStartMinutes, d.crewBaseEarlierStartMinutes),
            crewBaseExtraMinutes: try value(.crewBaseExtraMinutes, d.crewBaseExtraMinutes),
            crewBaseCrewCostFactor: try value(.crewBaseCrewCostFactor, d.crewBaseCrewCostFactor),
            pierInstallation: try value(.pierInstallation, d.pierInstallation),
            pierMonthly: try value(.pierMonthly, d.pierMonthly),
            pierBuildDays: try value(.pierBuildDays, d.pierBuildDays),
            pierReservedSlots: try value(.pierReservedSlots, d.pierReservedSlots),
            pierTurnaroundFactor: try value(.pierTurnaroundFactor, d.pierTurnaroundFactor),
            transferCentreInstallation: try value(.transferCentreInstallation, d.transferCentreInstallation),
            transferCentreMonthly: try value(.transferCentreMonthly, d.transferCentreMonthly),
            transferCentreBuildDays: try value(.transferCentreBuildDays, d.transferCentreBuildDays),
            transferMinimumConnectMinutes: try value(.transferMinimumConnectMinutes, d.transferMinimumConnectMinutes),
            transferMaximumLayoverMinutes: try value(.transferMaximumLayoverMinutes, d.transferMaximumLayoverMinutes),
            transferThroughFareDiscount: try value(.transferThroughFareDiscount, d.transferThroughFareDiscount),
            transferConnectionQuality: try value(.transferConnectionQuality, d.transferConnectionQuality),
            transferLayoverPenalty: try value(.transferLayoverPenalty, d.transferLayoverPenalty),
            transferMaximumDetour: try value(.transferMaximumDetour, d.transferMaximumDetour),
            transferSpokesPerHub: try value(.transferSpokesPerHub, d.transferSpokesPerHub),
            transferMarketsPerHub: try value(.transferMarketsPerHub, d.transferMarketsPerHub))
    }

    public var isValid: Bool {
        let money = [loungeInstallation, groundInstallation, loungeMonthly, groundMonthly,
                     crewBaseInstallation, crewBaseMonthly, transferCentreInstallation, transferCentreMonthly]
            + hangarInstallation + hangarMonthly + pierInstallation + pierMonthly
        let days = loungeBuildDays + groundBuildDays + hangarBuildDays + [crewBaseBuildDays, transferCentreBuildDays]
            + pierBuildDays
        return money.allSatisfy { $0.cents >= 0 && $0.cents <= 1_000_000_000_000 }
            && (0...0.25).contains(loungeComfortPerLevel) && (0...0.25).contains(loungeComfortReputationCap)
            && (0...0.4).contains(groundRiskReductionPerLevel)
            && loungeBuildDays.count == 2 && groundBuildDays.count == 2
            && [hangarInstallation.count, hangarMonthly.count, hangarBuildDays.count,
                hangarCheckDays.count, hangarCheckCostFactor.count].allSatisfy { $0 == 2 }
            && days.allSatisfy { (0...730).contains($0) }
            && hangarCheckDays.allSatisfy { (1...30).contains($0) }
            && hangarCheckCostFactor.allSatisfy { (0.1...1).contains($0) }
            && (0...180).contains(crewBaseEarlierStartMinutes) && (0...360).contains(crewBaseExtraMinutes)
            && crewBaseExtraMinutes >= crewBaseEarlierStartMinutes
            && (0.1...1).contains(crewBaseCrewCostFactor)
            && piersAreValid
            && transfersAreValid
    }

    /// The pier's levels, apart for the same reason as the connection rules.
    private var piersAreValid: Bool {
        let counts = [pierInstallation.count, pierMonthly.count, pierBuildDays.count,
                      pierReservedSlots.count, pierTurnaroundFactor.count].allSatisfy { $0 == 2 }
        let slots = pierReservedSlots.allSatisfy { (0...200).contains($0) }
        let turnaround = pierTurnaroundFactor.allSatisfy { (0.3...1).contains($0) }
        return counts && slots && turnaround
    }

    /// The connection rules, apart so neither check grows past what the
    /// type checker handles quickly.
    private var transfersAreValid: Bool {
        let window = (0...240).contains(transferMinimumConnectMinutes)
            && transferMaximumLayoverMinutes > transferMinimumConnectMinutes
            && transferMaximumLayoverMinutes <= 1_440
        let factors = (0...0.9).contains(transferThroughFareDiscount)
            && (0.05...1).contains(transferConnectionQuality)
            && (0...0.9).contains(transferLayoverPenalty)
            && (1...3).contains(transferMaximumDetour)
        let caps = (2...200).contains(transferSpokesPerHub) && (1...500).contains(transferMarketsPerHub)
        return window && factors && caps
    }
}
