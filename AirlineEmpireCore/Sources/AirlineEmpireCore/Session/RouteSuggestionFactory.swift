extension GameState {
    /// A pre-filled route offer for one chosen pair — "open a route from
    /// home" on an airport's page — with the demand hint filled from the
    /// same estimator `marketCandidates` and `marketOpportunities` use.
    ///
    /// The airport screen used to build this itself, with a hand-written
    /// `expectedDailyPassengers: 0` and the reference fare worked out in the
    /// view (MGMT-22): pricing logic outside Core, and a fake count that any
    /// sheet showing the hint would have printed as "≈0 passengers/day".
    /// One pair only, so it skips the airframe pricing the ranked lists do.
    ///
    /// Nil when either airport is unknown, the two are the same, or there
    /// is no distance between them.
    public func routeSuggestion(from origin: AirportCode, to destination: AirportCode,
                                catalog: ContentCatalog) -> FirstRouteSuggestion? {
        guard origin != destination,
              let spec = catalog.airport(destination), catalog.airport(origin) != nil,
              let distance = catalog.distanceKm(origin, destination) else { return nil }
        let date = currentDate
        let tuning = catalog.tuning.demand
        let quality = DemandSystem.representativeStarterQuality(tuning: tuning)
        let outbound = DemandSystem.expectedCapturedPassengers(
            pool: DemandSystem.demandPool(from: origin, to: destination, date: date,
                                          economicIndex: world.economicIndex,
                                          catalog: catalog),
            fareRatio: 1.0, quality: quality, tuning: tuning)
        let inbound = DemandSystem.expectedCapturedPassengers(
            pool: DemandSystem.demandPool(from: destination, to: origin, date: date,
                                          economicIndex: world.economicIndex,
                                          catalog: catalog),
            fareRatio: 1.0, quality: quality, tuning: tuning)
        return FirstRouteSuggestion(
            origin: origin, destination: destination,
            destinationCity: spec.city, distanceKm: distance,
            expectedDailyPassengers: Int((outbound + inbound).rounded()),
            referenceFare: Money(rounding: DemandSystem.referenceFare(
                distanceKm: distance, tuning: tuning)))
    }
}
