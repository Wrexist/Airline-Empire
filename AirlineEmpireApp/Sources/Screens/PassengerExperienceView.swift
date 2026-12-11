import SwiftUI
import AirlineEmpireCore

/// A quote is keyed by the airline, the proposed and installed tiers and the
/// game day.
///
/// It was keyed on a controller revision that moves on every tick, so the
/// quote restarted every 3.75 s at 1× and blanked itself while it ran —
/// the spinner came back, Apply switched off and an open confirmation lost
/// its text. The passengers and reputation it prices move at the daily
/// update. A route, fare or fleet change made elsewhere re-quotes when this
/// screen appears again, which is when `task` restarts.
private struct ServiceQuoteRequest: Equatable {
    let airline: AirlineID
    let proposed: ServiceTier
    let installed: ServiceTier
    let day: Int64
}

/// Passenger Experience & Reputation: what the airline's reputation is made
/// of, where it is heading, and what a service-tier decision costs.
///
/// This replaces the old tier radio buttons that submitted
/// `SetServiceTierCommand` on tap. Choosing a tier now sets a draft; the
/// screen quotes the change from Core and only submits after a confirmation.
/// Nothing here calculates a gameplay effect of its own — the forecast is
/// `ServicePolicyPreview`, and the components are the simulation's own state.
struct PassengerExperienceView: View {
    @Environment(GameController.self) private var controller
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var draft: ServiceTier?
    @State private var preview: ServicePolicyPreview?
    @State private var pending: ServiceTier?
    @State private var confirming = false
    @State private var saved = false
    /// The driver cards' minimum width grows with the text. Each title is a
    /// single word, so wrapping would split it ("Punc-tuality") and the fixed
    /// 165pt column truncated it at the larger sizes; a wider column lets the
    /// word fit whole, falling to fewer columns as the type grows.
    @ScaledMetric(relativeTo: .subheadline) private var driverCardMinimum: CGFloat = 165

    /// The capture tests render the review state without a tap.
    init(initialDraft: ServiceTier? = nil) {
        _draft = State(initialValue: initialDraft)
    }

    private var installedTier: ServiceTier? {
        controller.snapshot?.playerAirline?.serviceTier
    }

    private var proposedTier: ServiceTier? {
        guard let installed = installedTier else { return nil }
        return draft ?? installed
    }

    private var isChange: Bool {
        guard let installed = installedTier, let proposed = proposedTier else { return false }
        return proposed != installed
    }

    private var command: SetServiceTierCommand? {
        guard let player = controller.snapshot?.playerAirline,
              let proposed = proposedTier, proposed != player.serviceTier else { return nil }
        return SetServiceTierCommand(airline: player.id, tier: proposed)
    }

    private var quoteRequest: ServiceQuoteRequest? {
        guard let snapshot = controller.snapshot,
              let player = snapshot.playerAirline else { return nil }
        return ServiceQuoteRequest(airline: player.id, proposed: proposedTier ?? player.serviceTier,
                                   installed: player.serviceTier,
                                   day: snapshot.clock.now.dayIndex)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: AETheme.spacingM) {
                if let snapshot = controller.snapshot,
                   let player = snapshot.playerAirline,
                   let catalog = controller.catalog {
                    overallCard(player: player, catalog: catalog)
                    driversPanel(snapshot: snapshot, player: player, catalog: catalog)
                    tierPanel(installed: player.serviceTier,
                              proposed: proposedTier ?? player.serviceTier,
                              hasGroundExperience: snapshot.playerHasCapability(.groundExperience),
                              catalog: catalog)
                    forecastPanel(installed: player.serviceTier,
                                  proposed: proposedTier ?? player.serviceTier)
                    inputsPanel(snapshot: snapshot, player: player, catalog: catalog)
                    actions
                    if saved {
                        Label("Service tier saved", systemImage: "checkmark.circle.fill")
                            .font(.subheadline).foregroundStyle(AETheme.positive)
                            .accessibilityIdentifier("ae-service-saved")
                    }
                } else {
                    LoadingState(message: "Reading your passenger experience")
                        .frame(minHeight: 240)
                }
            }
            .aePageInsets()
            .frame(maxWidth: 920)
            .frame(maxWidth: .infinity)
        }
        .aeScreenBackground()
        .navigationTitle("Passenger experience")
        .navigationBarTitleDisplayMode(.inline)
        .aeTimeToolbar()
        // The links onward go to real routes and aircraft, so a stack that can
        // push this screen must be able to push those too — otherwise the link
        // is silently inert from wherever it was reached (tasks/BUGS.md
        // BUG-030). Declared here rather than relied on from a parent.
        .navigationDestination(for: RouteID.self) { RouteDetailView(routeID: $0) }
        .navigationDestination(for: AircraftID.self) { AircraftDetailView(aircraftID: $0) }
        .task(id: quoteRequest) { await refreshQuote() }
        .onChange(of: controller.snapshot?.playerAirline?.serviceTier) { _, value in
            if let pending, pending == value {
                draft = nil
                self.pending = nil
                saved = true
            } else if value != nil {
                saved = false
            }
        }
        .onChange(of: controller.lastRejection) { _, value in if value != nil { pending = nil } }
        .confirmationDialog(
            "Change to \(proposedTier.map(Vocab.serviceTier) ?? "this") service?",
            isPresented: $confirming, titleVisibility: .visible) {
            if let command {
                Button("Apply Service Tier") {
                    if controller.submit(command) == nil { pending = command.tier }
                }
                Button("Cancel", role: .cancel) { }
            }
        } message: {
            Text(confirmationMessage)
        }
    }

    // MARK: Overall

    private func overallCard(player: Airline, catalog: ContentCatalog) -> some View {
        let multiplier = player.reputation.demandMultiplier(tuning: catalog.tuning.reputation)
        return AECard {
            VStack(alignment: .leading, spacing: AETheme.spacingS) {
                AESectionHeader(text: "Overall reputation", systemImage: "star.circle")
                Group {
                    // The multiplier goes under the score at accessibility sizes:
                    // side by side it broke "demand" across lines.
                    if typeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: AETheme.spacingXS) {
                            scoreText(player)
                            demandText(multiplier, alignment: .leading)
                        }
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: AETheme.spacingS) {
                            scoreText(player)
                            Spacer(minLength: AETheme.spacingS)
                            demandText(multiplier, alignment: .trailing)
                        }
                    }
                }
                Text(Self.blendSentence)
                    .font(.subheadline)
                    .foregroundStyle(AETheme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
                if player.administrationCount > 0 {
                    Label("After \(player.administrationCount) administration\(player.administrationCount == 1 ? "" : "s"), every component still carries a lasting scar.",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(AETheme.caution)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func scoreText(_ player: Airline) -> some View {
        Text(Format.percent(player.reputation.score))
            .font(AEType.hero)
            .accessibilityIdentifier("ae-reputation-score")
    }

    private func demandText(_ multiplier: Double, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            Text("demand ×\(Format.decimal(multiplier, places: 2))")
                .font(AEType.metricCompact)
                .foregroundStyle(multiplier >= 1 ? AETheme.positive : AETheme.caution)
                .fixedSize(horizontal: false, vertical: true)
            Text("today").font(AEType.caption).foregroundStyle(AETheme.mutedText)
        }
    }

    // MARK: Drivers

    private func driversPanel(snapshot: GameState, player: Airline,
                              catalog: ContentCatalog) -> some View {
        let comfort = FleetComfortSnapshot.make(airline: player.id, state: snapshot, catalog: catalog)
        let hasGroundExperience = snapshot.playerHasCapability(.groundExperience)
        let serviceTarget = ReputationSystem.serviceTarget(
            for: player.serviceTier, isPlayer: true,
            hasGroundExperience: hasGroundExperience, tuning: catalog.tuning.reputation)
        // What the capability actually adds at this tier: the bump is
        // clamped at 100%, so at Premium it can be less than the full bonus.
        let groundGain = serviceTarget - ReputationSystem.serviceTarget(
            for: player.serviceTier, isPlayer: true,
            hasGroundExperience: false, tuning: catalog.tuning.reputation)
        let columns = typeSize.isAccessibilitySize
            ? [GridItem(.flexible(), alignment: .topLeading)]
            : [GridItem(.adaptive(minimum: driverCardMinimum), spacing: AETheme.spacingS, alignment: .topLeading)]
        return VStack(alignment: .leading, spacing: AETheme.spacingS) {
            AESectionHeader(text: "What it is made of", systemImage: "chart.bar.doc.horizontal")
            LazyVGrid(columns: columns, alignment: .leading, spacing: AETheme.spacingS) {
                driverCard(
                    icon: "clock.badge.checkmark", title: "Punctuality",
                    value: player.reputation.punctuality,
                    detail: "On-time share of the flights you complete. Aircraft condition, tight schedules and storms cause delays.")
                driverCard(
                    icon: "checkmark.shield", title: "Reliability",
                    value: player.reputation.reliability,
                    detail: "Share of scheduled flights you complete rather than cancel. Worn airframes, airport closures and strikes cost you here.")
                driverCard(
                    icon: "cup.and.saucer", title: "Service",
                    value: player.reputation.service,
                    detail: serviceDetail(target: serviceTarget, hasGroundExperience: hasGroundExperience,
                                          groundGain: groundGain))
                driverCard(
                    icon: "chair.lounge", title: "Comfort",
                    value: player.reputation.comfort,
                    detail: Self.comfortDetail(comfort,
                                               loungeCap: catalog.tuning.airportServices.loungeComfortReputationCap))
                driverCard(
                    icon: "tag", title: "Value",
                    value: player.reputation.valuePerception,
                    detail: "Whether your fares feel worth it: the quality you deliver measured against how your fares compare with the market. Your average fare sits at \(Format.percent(player.reputation.farePositionEWMA)) of the reference fare.")
            }
        }
    }

    private func serviceDetail(target: Double, hasGroundExperience: Bool,
                               groundGain: Double) -> String {
        var detail = "The onboard product you pay for. Your service tier sets the level this drifts toward: \(Format.percent(target))."
        if hasGroundExperience {
            // Core's bonus after its clamp, not a hand-typed "8" (MGMT-19).
            let points = Int((groundGain * 100).rounded())
            detail += points > 0
                ? " Your ground-experience capability adds \(points) \(points == 1 ? "point" : "points")."
                : " Your ground-experience capability has nothing left to add: this tier is already at the ceiling."
        }
        return detail
    }

    /// The reputation blend, from Core's own weights, so the sentence cannot
    /// drift from the score the next time they are retuned (MGMT-19).
    static var blendSentence: String {
        let w = Reputation.weights
        return "Reputation multiplies demand. It blends punctuality \(Format.percent(w.punctuality)), reliability \(Format.percent(w.reliability)), service \(Format.percent(w.service)), comfort \(Format.percent(w.comfort)) and value \(Format.percent(w.valuePerception)), and moves both ways over weeks, not days."
    }

    /// The comfort card's text. The lounge figures are Core's: the lift
    /// after the clamp at 100% and the tuning's cap (plan §9.7), so the copy
    /// cannot promise more than the drift delivers.
    static func comfortDetail(_ comfort: FleetComfortSnapshot?, loungeCap: Double) -> String {
        let cap = Int((loungeCap * 100).rounded())
        guard let comfort else {
            return "Seat-weighted comfort of your cabins: premium seats and onboard upgrades. Lounges on your routes add up to \(cap) points. Aircraft age affects reliability, not comfort."
        }
        let points = Int((comfort.loungeGain * 100).rounded())
        let lounges = points > 0
            ? "Your lounges add \(points) \(points == 1 ? "point" : "points") of a possible \(cap)."
            : "Lounges at the airports your aircraft fly from add up to \(cap) points."
        return "Seat-weighted comfort of your cabins across \(comfort.aircraftCount) aircraft — \(Format.percent(comfort.premiumSeatShare)) premium seats, \(Format.decimal(comfort.upgradeLevelsPerSeat, places: 1)) onboard upgrade levels per seat. \(lounges) Aircraft age affects reliability, not comfort."
    }

    private func driverCard(icon: String, title: String, value: Double,
                            detail: String) -> some View {
        let clamped = min(1, max(0, value))
        let tint = clamped >= 0.75 ? AETheme.positive : clamped >= 0.45 ? AETheme.caution : AETheme.negative
        return VStack(alignment: .leading, spacing: AETheme.spacingS) {
            // The value sits with the bar rather than beside the title: at a
            // two-column width the title only had room to break mid-word
            // ("Punc-tuality").
            HStack(spacing: AETheme.spacingS) {
                if !typeSize.isAccessibilitySize {
                    Image(systemName: icon)
                        .font(.subheadline)
                        .foregroundStyle(tint)
                        .frame(width: 30, height: 30)
                        .background(tint.opacity(0.12), in: .rect(cornerRadius: AETheme.cornerRadiusSmall))
                        .accessibilityHidden(true)
                }
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            HStack(spacing: AETheme.spacingS) {
                ProgressView(value: clamped).tint(tint)
                    .frame(maxWidth: .infinity)
                Text(Format.percent(clamped))
                    .font(AEType.metricCompact)
                    .foregroundStyle(tint)
                    .fixedSize()
            }
            Text(detail)
                .font(AEType.caption)
                .foregroundStyle(AETheme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(AETheme.spacingM)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AETheme.cardBackground, in: AETheme.cardShape)
        .overlay(AETheme.cardShape.stroke(AETheme.surfaceRim.opacity(0.45), lineWidth: 0.5))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title), \(Format.percent(clamped)). \(detail)")
    }

    // MARK: Service tier

    private func tierPanel(installed: ServiceTier, proposed: ServiceTier,
                           hasGroundExperience: Bool,
                           catalog: ContentCatalog) -> some View {
        AircraftPanel {
            VStack(alignment: .leading, spacing: AETheme.spacingM) {
                AirportHeading(title: "Airline service tier", icon: "cup.and.saucer")
                Text("One tier for the whole airline. Every carried passenger costs more as the tier rises, and the service component drifts toward the tier's target over the following weeks.")
                    .font(.caption).foregroundStyle(AETheme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: AETheme.spacingS) {
                    ForEach(ServiceTier.allCases, id: \.self) { tier in
                        tierChoice(tier, installed: installed, proposed: proposed,
                                   hasGroundExperience: hasGroundExperience, catalog: catalog)
                    }
                }
                Divider()
                ViewThatFits(in: .horizontal) {
                    HStack {
                        currentProposed(installed: installed, proposed: proposed)
                        Spacer(minLength: AETheme.spacingS)
                        if !isChange {
                            Text("No change selected")
                                .font(.caption).foregroundStyle(AETheme.mutedText)
                        }
                    }
                    VStack(alignment: .leading, spacing: 5) {
                        currentProposed(installed: installed, proposed: proposed)
                        if !isChange {
                            Text("No change selected").font(.caption).foregroundStyle(AETheme.mutedText)
                        }
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    private func currentProposed(installed: ServiceTier, proposed: ServiceTier) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Current: \(Vocab.serviceTier(installed))")
                .font(.caption)
            Text(installed == proposed ? "Proposed: \(Vocab.serviceTier(proposed))"
                 : "Proposed: \(Vocab.serviceTier(proposed)) →")
                .font(.caption.weight(.semibold))
                .foregroundStyle(isChange ? AETheme.accent : AETheme.mutedText)
                .accessibilityIdentifier("ae-service-proposed")
        }
    }

    private func tierChoice(_ tier: ServiceTier, installed: ServiceTier,
                            proposed: ServiceTier, hasGroundExperience: Bool,
                            catalog: ContentCatalog) -> some View {
        let perPax = catalog.tuning.reputation.serviceCostPerPax(tier)
        // The same target the forecast and the Service card quote, ground
        // experience included. The raw tuning value left this row 8 points
        // below them once the capability was built (MGMT-03).
        let target = ReputationSystem.serviceTarget(
            for: tier, isPlayer: true, hasGroundExperience: hasGroundExperience,
            tuning: catalog.tuning.reputation)
        let selected = proposed == tier
        let color = selected ? AETheme.accent : AETheme.surfaceRim
        return Button {
            draft = tier
            saved = false
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: AETheme.spacingS) {
                    Text(Vocab.serviceTier(tier)).font(.headline)
                    if tier == installed {
                        AEBadge(text: "current", color: AETheme.positive, icon: "checkmark")
                    }
                    if selected && tier != installed {
                        AEBadge(text: "proposed", color: AETheme.accent)
                    }
                    Spacer(minLength: 0)
                }
                Text(Vocab.serviceTierDetail(tier))
                    .font(.caption).foregroundStyle(AETheme.mutedText)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Text("\(exactMoney(perPax)) per passenger · service target \(Format.percent(target))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(selected ? AETheme.accent : AETheme.mutedText)
            }
            .padding(AETheme.spacingM)
            .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            .background(selected ? AETheme.accent.opacity(0.12) : .clear,
                        in: .rect(cornerRadius: AETheme.cornerRadiusSmall))
            .overlay {
                RoundedRectangle(cornerRadius: AETheme.cornerRadiusSmall)
                    .strokeBorder(color, lineWidth: selected ? 2 : 1)
            }
            .contentShape(RoundedRectangle(cornerRadius: AETheme.cornerRadiusSmall))
        }
        .buttonStyle(.aePress)
        .disabled(pending != nil)
        .accessibilityIdentifier("ae-service-tier-\(tier.rawValue)")
        .accessibilityLabel("\(Vocab.serviceTier(tier)) service, \(exactMoney(perPax)) per passenger, service target \(Format.percent(target))")
        .accessibilityValue(tier == installed ? "Currently installed" : selected ? "Proposed" : "")
        .accessibilityHint("Preview this tier before applying")
        .modifier(SelectedTraitModifier(selected: selected))
    }

    // MARK: Forecast

    private func forecastPanel(installed: ServiceTier, proposed: ServiceTier) -> some View {
        AircraftPanel {
            VStack(alignment: .leading, spacing: AETheme.spacingM) {
                AirportHeading(title: "Forecast", icon: "chart.bar.fill")
                    .accessibilityIdentifier("ae-service-forecast")
                Text(isChange
                     ? "Simulated change from your installed \(Vocab.serviceTier(installed)) tier."
                     : "Your installed tier. Choose a different tier to compare.")
                    .font(.caption).foregroundStyle(AETheme.mutedText)
                if let preview {
                    LazyVGrid(columns: typeSize.isAccessibilitySize
                              ? [GridItem(.flexible())]
                              : [GridItem(.adaptive(minimum: 150), spacing: AETheme.spacingM)],
                              alignment: .leading, spacing: AETheme.spacingM) {
                        metric("Service cost / passenger",
                               Format.money(preview.proposedCostPerPassenger),
                               change: moneyChange(preview.costPerPassengerChange, preview.isChange))
                        metric("Monthly service cost",
                               Format.money(preview.estimatedMonthlyCostProposed),
                               change: moneyChange(preview.estimatedMonthlyCostChange, preview.isChange))
                        metric("Service heading toward",
                               Format.percent(preview.proposedServiceTarget),
                               change: pointsChange(preview.proposedServiceTarget - preview.currentServiceTarget, preview.isChange))
                        metric("Demand once settled",
                               "×\(Format.decimal(preview.multiplierIfServiceSettlesProposed, places: 2))",
                               change: multiplierChange(preview, preview.isChange))
                    }
                    Text(preview.referenceMonthlyPassengers == 0 || preview.servedRoutes == 0
                         ? "No routes with operational aircraft are flying yet, so the recurring cost is quoted at zero passengers."
                         : "Based on \(Format.count(Int64(preview.referenceMonthlyPassengers))) passengers over a 30-day reference month across \(preview.servedRoutes) \(preview.servedRoutes == 1 ? "route" : "routes") at today's demand, fares and aircraft assignment.")
                        .font(.caption).foregroundStyle(AETheme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                    if isChange, preview.estimatedMonthlyCostChange > .zero {
                        Label("This raises your recurring service cost. Reputation does not change on the day you apply — the service component drifts toward its target over the following weeks.", systemImage: "info.circle")
                            .font(.caption).foregroundStyle(AETheme.caution)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("ae-service-gradual-note")
                    }
                    DisclosureGroup("How this is estimated") {
                        VStack(alignment: .leading, spacing: AETheme.spacingS) {
                            Text("Service is charged per carried passenger. The monthly figure applies the tier's rate to a 30-day reference volume from today's demand, fares and aircraft assignment; your actual spend follows the passengers you actually carry.")
                            Text("Reputation responds gradually. The service component drifts toward the tier's target at the simulation's own daily rate, so applying a tier changes no reputation today.")
                            Text("“Demand once settled” is the engine's own demand multiplier if service reaches its target and punctuality, reliability, comfort and fares stay where they are. It is not a passenger forecast.")
                            Text("Onboard aircraft upgrades are billed separately and are unchanged here. Airport lounges improve ground comfort, which the demand engine counts separately from the comfort component.")
                        }
                        .font(.caption2).foregroundStyle(AETheme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, AETheme.spacingS)
                    }
                    .font(.subheadline)
                    .tint(AETheme.mutedText)
                } else {
                    ProgressView("Calculating your service forecast…").font(.caption)
                        .accessibilityIdentifier("ae-service-forecast-loading")
                }
            }
        }
    }

    private func multiplierChange(_ preview: ServicePolicyPreview, _ show: Bool) -> String? {
        guard show else { return nil }
        let difference = preview.multiplierIfServiceSettlesProposed - preview.multiplierIfServiceSettlesNow
        let sign = difference >= 0 ? "+" : "−"
        return "\(sign)\(Format.decimal(abs(difference), places: 2)) once settled"
    }

    private func metric(_ title: String, _ value: String, change: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(AETheme.mutedText)
            Text(value).font(.title3.bold()).monospacedDigit()
            if let change {
                Text(change).font(.caption).foregroundStyle(AETheme.accent)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    // MARK: Inputs

    private func inputsPanel(snapshot: GameState, player: Airline,
                             catalog: ContentCatalog) -> some View {
        let routes = snapshot.routes(of: player.id)
        let fleet = snapshot.fleet(of: player.id)
        let commitments = player.airportServiceCommitments(tuning: catalog.tuning.airportServices)
        return AEPanel {
            VStack(alignment: .leading, spacing: AETheme.spacingS) {
                AESectionHeader(text: "Manage what drives this", systemImage: "slider.horizontal.3")
                inputLink(icon: "point.topleft.down.to.point.bottomright.curvepath",
                          title: "Route fares",
                          detail: "\(routes.count) \(routes.count == 1 ? "route" : "routes") · value and punctuality") {
                    RoutesList().navigationTitle("Routes").aeTimeToolbar()
                }
                inputLink(icon: "airplane",
                          title: "Aircraft cabins",
                          detail: "\(fleet.count) aircraft · comfort and reliability") {
                    FleetList().navigationTitle("Fleet").aeTimeToolbar()
                }
                if commitments.isEmpty {
                    inputLink(icon: "building.2",
                              title: "Airport services",
                              detail: "None yet · lounges and ground services") {
                        AirportBrowserView()
                    }
                } else {
                    ForEach(Array(commitments.prefix(4)), id: \.airport) { commitment in
                        inputLink(icon: "building.2",
                                  title: "\(commitment.airport.raw) services",
                                  detail: "\(Format.money(commitment.monthly))/month") {
                            AirportDetailView(code: commitment.airport, initialSection: .facilities)
                        }
                    }
                    if commitments.count > 4 {
                        Text("+\(commitments.count - 4) more station\(commitments.count - 4 == 1 ? "" : "s") in Airports")
                            .font(.caption).foregroundStyle(AETheme.mutedText)
                    }
                }
            }
        }
    }

    private func inputLink<Destination: View>(icon: String, title: String, detail: String,
                                              @ViewBuilder destination: () -> Destination) -> some View {
        NavigationLink {
            destination()
        } label: {
            HStack(spacing: AETheme.spacingS) {
                Image(systemName: icon)
                    .font(.subheadline).foregroundStyle(AETheme.accent)
                    .frame(width: 22)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline.weight(.medium))
                    Text(detail).font(.caption).foregroundStyle(AETheme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: AETheme.spacingS)
                Image(systemName: "chevron.right")
                    .font(.caption).foregroundStyle(AETheme.mutedText)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.aePress)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    // MARK: Actions

    private var actions: some View {
        VStack(spacing: AETheme.spacingS) {
            if isChange {
                Text("Service cost is recurring, per passenger. Reputation responds gradually.")
                    .font(.caption).foregroundStyle(AETheme.mutedText)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button { confirming = true } label: {
                VStack(spacing: 4) {
                    Text("Apply Service Tier").font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    if let preview, isChange {
                        Text("about \(signedMoney(preview.estimatedMonthlyCostChange)) per month at today's passengers")
                            .font(.caption).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 52)
                .multilineTextAlignment(.center)
            }
            .buttonStyle(AEButtonStyle(role: .primary, expandedLabel: typeSize.isAccessibilitySize))
            // `preview` is nil only until these two tiers have been quoted
            // once; a daily re-quote keeps the last figures (`refreshQuote`).
            .disabled(!isChange || pending != nil || preview == nil
                || command.map { controller.precheck($0) != nil } ?? true)
            .accessibilityIdentifier("ae-service-apply")
            if let command, let rejection = controller.precheck(command) {
                Text(rejection.message).font(.caption).foregroundStyle(AETheme.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                draft = nil
                saved = false
            } label: {
                Text("Reset Changes")
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .disabled(!isChange || pending != nil)
            .accessibilityIdentifier("ae-service-reset")
        }
    }

    // MARK: Plumbing

    private func refreshQuote() async {
        guard let request = quoteRequest,
              let state = controller.snapshot,
              let catalog = controller.catalog else { return }
        // Only a different question takes the old answer down. The same two
        // tiers on a new day keep their figures — and Apply, and an open
        // confirmation's text — until the new quote lands.
        if preview?.proposedTier != request.proposed || preview?.currentTier != request.installed {
            preview = nil
        }
        // Debounce a rapid run through the tiers; only pure Core work leaves
        // the main actor and a cancelled result is discarded.
        do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
        let airline = request.airline, tier = request.proposed
        let result = await Task.detached(priority: .userInitiated) {
            ServicePolicyPreview.make(airline: airline, tier: tier, state: state, catalog: catalog)
        }.value
        guard !Task.isCancelled else { return }
        preview = result
    }

    private var confirmationMessage: String {
        guard let preview, let proposed = proposedTier else { return "" }
        return "\(signedMoney(preview.costPerPassengerChange)) per passenger — about \(signedMoney(preview.estimatedMonthlyCostChange)) a month at today's passengers. Service reputation drifts toward \(Format.percent(preview.proposedServiceTarget)) over the following weeks; it does not change today. \(Vocab.serviceTier(proposed)) service is a recurring commitment."
    }

    private func moneyChange(_ change: Money, _ show: Bool) -> String? {
        guard show else { return nil }
        return "\(signedMoney(change)) vs current"
    }

    private func pointsChange(_ change: Double, _ show: Bool) -> String? {
        guard show else { return nil }
        let sign = change >= 0 ? "+" : "−"
        return "\(sign)\(Format.percent(abs(change))) vs current"
    }

    private func signedMoney(_ amount: Money) -> String {
        "\(amount.cents >= 0 ? "+" : "−")\(Format.money(Money(cents: abs(amount.cents))))"
    }

    private func exactMoney(_ amount: Money) -> String {
        "$\(Format.decimal(amount.asDouble, places: 2))"
    }
}

/// Adds or removes the selected trait to match the state.
///
/// `accessibilityAddTraits` alone did not clear a trait that stopped applying:
/// a pass through the tiers left both the installed and the proposed tier
/// marked *Selected*, because the trait is additive on a stable element
/// identity. Removing it explicitly is what the API is for.
private struct SelectedTraitModifier: ViewModifier {
    let selected: Bool

    func body(content: Content) -> some View {
        content
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityRemoveTraits(selected ? [] : .isSelected)
    }
}
