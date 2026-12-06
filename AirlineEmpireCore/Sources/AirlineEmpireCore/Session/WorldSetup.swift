/// Standard world population: founds a deterministic cast of AI competitors
/// through the ordinary command pipeline (no back-door state construction).
/// Called at new-game time after the player's airline is founded.
public enum WorldSetup {
    /// Fictional-but-plausible carrier names. A name the player has already
    /// taken is skipped for the next free one, so the cast keeps its size
    /// and its archetypes (eight names for five slots).
    static let competitorNames = [
        "PacificBlue", "Aurora Atlantic", "SwiftJet", "Crown Meridian",
        "TerraLink", "Borealis Air", "Solaria Airways", "Windward Express",
    ]

    /// Founds up to `count` AI airlines, seeds each with capital and a
    /// starter aircraft, and lets CompetitorAISystem take it from there.
    ///
    /// At least half the cast is based in the player's own world region, at
    /// its busiest large airports; the rest at the busiest airports anywhere.
    /// The cast used to be the world's five most populous airports outright
    /// — Tokyo, Jakarta, Delhi, Shanghai, Seoul — and an AI expands only from
    /// where its aircraft sit, so a European start never met a rival:
    /// measured over five years from Stockholm, Barcelona and Singapore, no
    /// competitor ever entered a player market (docs/RIVAL_PRESSURE_AUDIT.md
    /// §3, BUG-043). The world must be able to contest the player's ideas.
    public static func createCompetitors(engine: SimulationEngine, count: Int,
                                         playerHome: AirportCode,
                                         startingCash: Money = Money.dollars(120_000_000)) {
        let catalog = engine.catalog
        let archetypes = AIArchetype.allCases
        // Busiest airports first, deterministically.
        let eligible = catalog.orderedAirportCodes
            .compactMap { catalog.airports[$0] }
            .filter { $0.code != playerHome && $0.runwayClass >= .large }
            .sorted { ($0.demographics.populationThousands, $0.code)
                > ($1.demographics.populationThousands, $1.code) }
        let playerRegion = catalog.airport(playerHome)?.region
        let nearbyCount = (count + 1) / 2
        var homes = Array(eligible.filter { $0.region == playerRegion }.prefix(nearbyCount))
        for airport in eligible where homes.count < count
            && !homes.contains(where: { $0.code == airport.code }) {
            homes.append(airport)
        }

        // Names in order, past any the player took: the duplicate check
        // used to reject that competitor outright — a player called
        // "SwiftJet" played against four rivals, with no regional carrier.
        // The archetype and livery stay with the slot.
        var names = competitorNames.filter { name in
            !engine.state.airlines.values.contains { $0.name == name }
        }[...]
        for (index, home) in homes.enumerated() {
            guard let name = names.popFirst() else { break }
            let profile = AIProfile(archetype: archetypes[index % archetypes.count])
            let result = engine.applyNow(FoundAirlineCommand(
                airlineName: name, kind: .ai,
                homeAirport: home.code, startingCash: startingCash,
                aiProfile: profile,
                // Distinct from the player's default and from each other, so
                // the map can tell four carriers apart at a glance.
                livery: Livery.forCompetitor(index: index)))
            guard result == .applied,
                  let airline = engine.state.airlines.values.first(where: {
                      $0.name == name
                  }) else { continue }
            // Starter aircraft in the archetype's preferred class; the AI
            // system employs it on its first decision day.
            let types = catalog.orderedAircraftTypeCodes
                .compactMap { catalog.aircraftTypes[$0] }
                .filter { profile.preferredCategories.contains($0.category) }
                .sorted { ($0.listPrice, $0.code) < ($1.listPrice, $1.code) }
            if let starter = types.first {
                if profile.prefersLeasing {
                    _ = engine.applyNow(LeaseAircraftCommand(
                        lessee: airline.id, type: starter.code, termMonths: 60))
                } else {
                    _ = engine.applyNow(BuyUsedAircraftCommand(
                        buyer: airline.id, type: starter.code,
                        ageYears: profile.usedAgeYears))
                }
            }
        }
    }
}
