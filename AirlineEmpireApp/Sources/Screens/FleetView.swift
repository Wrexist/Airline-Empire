import SwiftUI
import OSLog
import AirlineEmpireCore

/// The fleet.
///
/// Sortable, with totals, and with the two destructive actions — sell and
/// return — no longer reachable only by an unconfirmed swipe on an asset worth
/// tens of millions (UIUX_FORENSIC_AUDIT UI-006). Every aircraft now has a
/// detail screen, because `reliability` and `totalFlightHours` were computed
/// in Core and displayed nowhere (UI-018).
struct FleetList: View {
    @Environment(GameController.self) private var controller
    /// See `RoutesList.ownState` / `heldState`: `NetworkView` holds the sort
    /// and filter so a trip to Routes and back keeps them (APP-OPS-05).
    @State private var ownState = FleetListState()
    private let heldState: Binding<FleetListState>?
    /// See `RoutesList.openRoute` — the same reasoning.
    var acquireAircraft: (() -> Void)?

    init(state: Binding<FleetListState>? = nil, acquireAircraft: (() -> Void)? = nil) {
        self.heldState = state
        self.acquireAircraft = acquireAircraft
    }

    private var listState: Binding<FleetListState> { heldState ?? $ownState }
    private var sort: FleetSort { listState.wrappedValue.sort }
    private var filter: FleetFilter { listState.wrappedValue.filter }

    var body: some View {
        Group {
            if let catalog = controller.catalog {
                // Sort first, then filter: `matching` preserves order, so the
                // rows a filter leaves are in the same sequence they had in
                // the full list. Filtering first and sorting after would give
                // the same set in the same order here, but only by accident —
                // this way the property is the filter's, and it is tested.
                let all = sorted(controller.fleetCards)
                let cards = all.matching(filter)
                if all.isEmpty {
                    EmptyStateView(icon: "airplane",
                                   title: "No aircraft",
                                   message: "Buy or lease your first aircraft to start flying. Leasing keeps cash free while you learn a market.",
                                   actionTitle: acquireAircraft == nil ? nil : "Browse the market",
                                   action: acquireAircraft)
                        .padding(.horizontal, AETheme.spacingM)
                        .aeEmptyStatePlacement()
                } else {
                    List {
                        if let summary = controller.fleetSummary,
                           let board = controller.fleetBoard {
                            FleetSummaryRow(summary: summary, board: board)
                                .aeListRow()
                        }
                        // The bar only appears once there are enough aircraft
                        // for scanning to be work. At four aeroplanes a filter
                        // is a control that costs a row and saves nothing.
                        //
                        // It stays directly under the summary, where it has
                        // always been: the health board below it is the longer
                        // element, and moving the filter under the board would
                        // push a control players already reach for down the
                        // screen.
                        if all.count >= 8 || filter.isNarrowed {
                            FleetFilterBar(filter: listState.filter,
                                           categories: all.presentCategories)
                                .aeListRow()
                        }
                        // The fleet's own to-do list: idle airframes, the ones
                        // closing on a check, a lease coming up, and what
                        // cannot fly at all. BUG-059's finding was that the
                        // board counted idle aeroplanes and went no further;
                        // this names each one and links to its actions.
                        if let board = controller.fleetBoard, !board.rows.isEmpty {
                            FleetHealthBoard(board: board)
                                .aeListRow()
                        }
                        if cards.isEmpty {
                            // A filter that matches nothing must say so and
                            // offer the way back. An empty list under an
                            // active filter is otherwise indistinguishable
                            // from a fleet that has vanished.
                            VStack(alignment: .leading, spacing: AETheme.spacingS) {
                                Text("No aircraft match this filter.")
                                    .font(AEType.body)
                                Button("Show all \(all.count)") {
                                    listState.wrappedValue.filter = FleetFilter()
                                }
                                .buttonStyle(.aeSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, AETheme.spacingM)
                            .aeListRow()
                        }
                        ForEach(cards, id: \.id) { card in
                            // The list is the way into an aircraft's cabin
                            // (AE-049), idle or not; the board above is the
                            // way into its decisions.
                            NavigationLink(value: AircraftDetailLink(aircraftID: card.id,
                                                                     section: .cabin)) {
                                FleetRow(card: card, catalog: catalog)
                            }
                            .aeListRow()
                            // Same rule as the routes board: the first cell
                            // is the fleet summary, so `cells.firstMatch` is
                            // not an aircraft.
                            .accessibilityIdentifier("ae-fleet-row")
                        }
                    }
                    .listStyle(.plain)
                    .aeScreenBackground()
                    // Both counts: the prompt above the list appears and
                    // leaves as aircraft are given work, and it should do
                    // that as a movement rather than as a flicker.
                    .aeAnimation(AEMotion.content, value: cards.count)
                    .aeAnimation(AEMotion.content,
                                 value: controller.fleetBoard?.needsDecision.count ?? 0)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) { sortMenu }
                    }
                }
            } else {
                LoadingState(message: "Loading your fleet")
            }
        }
        // Registered here rather than on each stack that shows the fleet:
        // only this screen pushes the type, and it is pushed from four
        // stacks (the Airline tab, the briefing, Finance and Reputation).
        .navigationDestination(for: AircraftDetailLink.self) { link in
            AircraftDetailView(aircraftID: link.aircraftID, initialSection: link.section)
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort", selection: listState.sort) {
                ForEach(FleetSort.allCases, id: \.self) { option in
                    Text(option.title).tag(option)
                }
            }
        } label: {
            Label("Sort", systemImage: "arrow.up.arrow.down")
        }
        .accessibilityLabel("Sort fleet")
        .accessibilityValue(sort.title)
    }

    private func sorted(_ cards: [FleetCardModel]) -> [FleetCardModel] {
        switch sort {
        case .status:
            // Idle first: an unassigned aircraft is a lease burning for nothing.
            return cards.sorted { statusRank($0) < statusRank($1) }
        case .type:
            return cards.sorted { $0.typeName < $1.typeName }
        case .age:
            return cards.sorted { $0.ageYears > $1.ageYears }
        case .condition:
            return cards.sorted { $0.condition < $1.condition }
        }
    }

    private func statusRank(_ card: FleetCardModel) -> Int {
        if card.assignedRoute == nil && card.status.isActive { return 0 }
        if card.status.isInMaintenance { return 1 }
        if card.status.isOnOrder { return 2 }
        return 3
    }
}

/// The fleet list's sort and filter, held by whoever must keep them across
/// the list being taken off screen (see `FleetList.heldState`).
struct FleetListState {
    var sort: FleetSort = .status
    var filter = FleetFilter()
}

/// The filter bar (MASTER PROMPT 5 §17).
///
/// Three controls, each showing what it would leave. The counts are the point:
/// "Idle" beside a number tells the player whether the filter is worth tapping
/// before they tap it, and an option that would return nothing is disabled
/// rather than hidden — a control that silently disappears is harder to
/// understand than one that is visibly empty.
///
/// It filters; it does not compute. `FleetFilter` in Core decides what matches
/// what, and `FleetFilterTests` holds it to partitioning the fleet exactly
/// once, so the counts here and the rows below cannot disagree.
struct FleetFilterBar: View {
    @Binding var filter: FleetFilter
    let categories: [AircraftCategory]
    @Environment(GameController.self) private var controller
    @Environment(\.dynamicTypeSize) private var typeSize

    private var cards: [FleetCardModel] { controller.fleetCards }

    private func count(status: FleetFilter.Status) -> Int {
        cards.matching(FleetFilter(status: status,
                                   ownership: filter.ownership,
                                   category: filter.category)).count
    }

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: AETheme.spacingS))
            : AnyLayout(HStackLayout(spacing: AETheme.spacingS))
        return VStack(alignment: .leading, spacing: AETheme.spacingXS) {
            layout {
                Menu {
                    ForEach(FleetFilter.Status.allCases, id: \.self) { status in
                        let hits = count(status: status)
                        Button {
                            filter.status = status
                        } label: {
                            if filter.status == status {
                                Label("\(Vocab.fleetStatus(status)) \(hits)", systemImage: "checkmark")
                            } else {
                                Text("\(Vocab.fleetStatus(status)) \(hits)")
                            }
                        }
                        .disabled(hits == 0 && status != .all)
                        .accessibilityIdentifier("ae-fleet-status-\(status)")
                    }
                } label: {
                    filterLabel("\(Vocab.fleetStatus(filter.status)) \(count(status: filter.status))")
                }
                .accessibilityLabel("Aircraft status")
                .accessibilityValue(Vocab.fleetStatus(filter.status))
                .accessibilityIdentifier("ae-fleet-status-filter")

                Menu {
                    Picker("Ownership", selection: $filter.ownership) {
                        ForEach(FleetFilter.Ownership.allCases, id: \.self) { option in
                            Text(Vocab.fleetOwnership(option)).tag(option)
                        }
                    }
                } label: {
                    filterLabel(filter.ownership == .all ? "Ownership" : Vocab.fleetOwnership(filter.ownership))
                }
                .accessibilityLabel("Aircraft ownership")
                .accessibilityValue(Vocab.fleetOwnership(filter.ownership))
                .accessibilityIdentifier("ae-fleet-ownership-filter")

                if categories.count > 1 {
                    Menu {
                        Picker("Aircraft type", selection: $filter.category) {
                            Text("All types").tag(Optional<AircraftCategory>.none)
                            ForEach(categories, id: \.self) { category in
                                Text(Vocab.category(category)).tag(Optional(category))
                            }
                        }
                    } label: {
                        filterLabel(filter.category.map(Vocab.category) ?? "Type")
                    }
                    .accessibilityLabel("Filter by aircraft type")
                    .accessibilityValue(filter.category.map(Vocab.category) ?? "All types")
                }
            }
            if filter.isNarrowed {
                // Frame inside the label, where the button hit-tests
                // (APP-OPS-02).
                Button { filter = FleetFilter() } label: {
                    Label("Reset", systemImage: "xmark.circle")
                        .font(.caption.weight(.medium))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("ae-fleet-reset-filters")
            }
        }
        .buttonStyle(.borderless)
        .aeAnimation(AEMotion.selection, value: filter.isNarrowed)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Fleet filters")
    }

    private func filterLabel(_ title: String) -> some View {
        HStack(spacing: 6) {
            Text(title).fixedSize(horizontal: false, vertical: true)
            Image(systemName: "chevron.down").font(.caption2)
                .accessibilityHidden(true)
        }
        .font(.caption.weight(.semibold))
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(AETheme.accent.opacity(0.08), in: Capsule())
    }
}

/// What the fleet costs and what it is, before the individual rows — the
/// question "am I over-fleeted?" had no answer anywhere in the app.
/// The fleet in one strip (MASTER PROMPT 4 §9).
///
/// This used to derive its own aggregates from the card array in a view body.
/// Two problems: the same arithmetic also lived on Home and the Routes board,
/// free to disagree; and `averageAge` divided by *every* card including
/// aircraft still on order, whose age is near zero — so ordering a new
/// aeroplane made the fleet look younger than it was. The numbers now come
/// from `FleetSummary` in Core, which counts delivered aircraft for age and
/// condition and is tested against the cards it summarises.
struct FleetSummaryRow: View {
    let summary: FleetSummary
    let board: FleetBoard

    private var details: [AEMetric] {
        var list = [
            AEMetric("In use", summary.utilization.map(Format.percent) ?? "\u{2014}"),
            AEMetric("Average age", summary.averageAgeYears.map { FleetRow.ageText($0, unit: " y") } ?? "\u{2014}"),
            AEMetric("Condition", summary.averageCondition.map(Format.percent) ?? "\u{2014}"),
            AEMetric("Needs a decision", "\(board.needsDecision.count)"),
            AEMetric("In check", "\(summary.inMaintenance)"),
            AEMetric("On order", "\(summary.onOrder)")
        ]
        if board.lowConditionCount > 0 {
            list.append(AEMetric("Condition low", "\(board.lowConditionCount)"))
        }
        if board.leaseEndingCount > 0 {
            list.append(AEMetric("Leases ending", "\(board.leaseEndingCount)"))
        }
        if summary.leasedCount > 0 {
            list.append(AEMetric("Monthly leases", Format.money(summary.monthlyLeaseCost)))
        }
        return list
    }

    var body: some View {
        AEManagementSummary(title: "Fleet statistics", metrics: [
            AEMetric("aircraft", "\(summary.total)"),
            AEMetric("flying", "\(summary.assigned)", tint: AETheme.positive),
            AEMetric("idle", "\(summary.idle)", tint: summary.idle > 0 ? AETheme.caution : nil)
        ], details: details, identifier: "ae-fleet-statistics")
        .accessibilityLabel("Fleet summary")
    }
}

/// The fleet's to-do list, ranked and grouped.
///
/// The summary strip counts idle aircraft and the list below holds every
/// aeroplane; neither answers "which one wants me now". This does: the flyable
/// aircraft with something to act on, then the ones that simply cannot fly
/// today, each row a link to that aircraft's own screen and actions.
///
/// It is deliberately short — four rows a group, with the rest left to the
/// list — so the board stays a priority list rather than a second copy of the
/// fleet.
struct FleetHealthBoard: View {
    @Environment(GameController.self) private var controller
    let board: FleetBoard

    private var isClear: Bool {
        board.needsDecision.isEmpty && board.unavailable.isEmpty
    }

    var body: some View {
        AEPanel {
            VStack(alignment: .leading, spacing: AETheme.spacingS) {
                HStack(spacing: AETheme.spacingS) {
                    AESectionHeader(text: "Fleet health", systemImage: "stethoscope")
                    Spacer(minLength: AETheme.spacingS)
                    if isClear {
                        AEBadge(text: "all clear", color: AETheme.positive,
                                icon: "checkmark")
                    } else if !board.dueSoon.isEmpty {
                        AEBadge(text: "\(board.dueSoon.count) check\(board.dueSoon.count == 1 ? "" : "s") due",
                                color: AETheme.caution, icon: "wrench")
                    }
                }
                if isClear {
                    Text("Every available aircraft is flying. Checks, deliveries and lease renewals appear here when they are due.")
                        .font(.caption).foregroundStyle(AETheme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                group("Needs a decision", rows: board.needsDecision)
                group("Unavailable", rows: board.unavailable)
                if !board.dueSoon.isEmpty {
                    Text("Checks estimated within \(Format.days(FleetAttentionThresholds.checkSoonDays)) are quoted at \(Format.money(board.dueSoonCost)) in total.")
                        .font(.caption2).foregroundStyle(AETheme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Fleet health")
        .accessibilityIdentifier("ae-fleet-health")
    }

    @ViewBuilder
    private func group(_ title: String, rows: [FleetBoard.Row]) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: AETheme.spacingXS) {
                Text(title.uppercased())
                    .font(AEType.eyebrow)
                    .foregroundStyle(AETheme.mutedText)
                    .accessibilityAddTraits(.isHeader)
                ForEach(rows.prefix(4), id: \.aircraftID) { row in
                    // Every row here is a decision — a route, a sale, a
                    // return — and those live under Operations. Opening on
                    // the seat map sent the player looking for them.
                    NavigationLink(value: AircraftDetailLink(aircraftID: row.aircraftID,
                                                             section: .operations)) {
                        FleetHealthRow(row: row,
                                       startYear: controller.snapshot?.meta.startYear ?? 2030)
                    }
                    .buttonStyle(.aePress)
                    .accessibilityIdentifier("ae-fleet-health-row")
                }
                if rows.count > 4 {
                    Text("+\(rows.count - 4) more in the list below")
                        .font(.caption2).foregroundStyle(AETheme.mutedText)
                }
            }
        }
    }
}

/// One aircraft on the board, in the same shape as every other so two can be
/// compared: what it is, where it is, what is wrong with it, and — when the
/// check is close — what it is quoted to cost.
struct FleetHealthRow: View {
    let row: FleetBoard.Row
    let startYear: Int
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        // No chevron of its own: the List row that holds the panel draws one
        // per link (seen in the store captures — adding a second one here for
        // APP-OPS-19 drew two side by side).
        content
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilityText)
    }

    @ViewBuilder
    private var content: some View {
        Group {
            // The badges need the row's full width at accessibility sizes; an
            // HStack beside the icon squeezed them into one syllable a line.
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: AETheme.spacingXS) {
                    Text(row.card.typeName).font(.subheadline.weight(.semibold))
                    whereText
                    chips
                }
            } else {
                HStack(alignment: .top, spacing: AETheme.spacingS) {
                    AEClayIcon(systemName: Vocab.categoryIcon(row.card.category), size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        // Two lines, not one: at one, "Pacifica PA-184
                        // Current" lost the word that tells two variants
                        // apart, which is the one word this row needs.
                        Text(row.card.typeName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        whereText
                        chips
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var whereText: some View {
        Text(whereLine)
            .font(.caption).foregroundStyle(AETheme.mutedText)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var chips: some View {
        if !row.issues.isEmpty || showsCheckChip {
            AEChipRow {
                ForEach(row.issues, id: \.self) { issue in
                    AEBadge(text: "\(Vocab.fleetIssue(issue)) · \(Vocab.fleetIssueDetail(issue, row: row))",
                            color: AETheme.caution,
                            icon: Vocab.fleetIssueIcon(issue))
                }
                if showsCheckChip, let days = row.checkDueInDays {
                    AEBadge(text: "Check in \(days)d · \(Format.money(row.checkCost))",
                            color: AETheme.caution, icon: "wrench")
                }
            }
        }
    }

    private var showsCheckChip: Bool {
        row.availability.isAvailable
            && (row.checkDueInDays ?? .max) <= FleetAttentionThresholds.checkSoonDays
    }

    private var whereLine: String {
        switch row.availability {
        case .inCheck(let until):
            return "In a check until \(Format.longDate(GameCalendar.date(at: until, startYear: startYear)))"
        case .onOrder(let deliveryAt):
            return "Arrives \(Format.longDate(GameCalendar.date(at: deliveryAt, startYear: startYear)))"
        case .available:
            if let assignment = row.assignment {
                return "\(assignment.origin.raw) – \(assignment.destination.raw) · \(assignment.dailyRoundTrips)×/day"
            }
            return "Idle at \(row.card.location.raw)"
        }
    }

    private var accessibilityText: String {
        var parts = [row.card.typeName, whereLine]
        for issue in row.issues {
            parts.append("\(Vocab.fleetIssue(issue)) \(Vocab.fleetIssueDetail(issue, row: row))")
        }
        if showsCheckChip, let days = row.checkDueInDays {
            parts.append("Check in \(Format.days(days)), \(Format.money(row.checkCost))")
        }
        return parts.joined(separator: ", ")
    }
}

struct FleetRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let card: FleetCardModel
    let catalog: ContentCatalog

    /// "<1y" under a year, whole years after. `decimal(places: 0)` showed a
    /// four-month-old aircraft as "0y" while VoiceOver said "less than a
    /// year old" (APP-OPS-25).
    static func ageText(_ years: Double, unit: String = "y") -> String {
        years < 1 ? "<1\(unit)" : "\(Format.decimal(years, places: 0))\(unit)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if typeSize.isAccessibilitySize {
                // The name gets its own line: beside a 40 pt icon and the
                // status badge it was squeezed to a few letters a line at
                // AX3 on an iPhone SE (APP-OPS-20).
                VStack(alignment: .leading, spacing: AETheme.spacingXS) {
                    HStack(spacing: AETheme.spacingS) {
                        AEClayIcon(systemName: Vocab.categoryIcon(card.category), size: 40)
                        Spacer(minLength: 0)
                        statusBadge
                    }
                    Text(card.typeName).font(.body.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                HStack(spacing: AETheme.spacingS) {
                    AEClayIcon(systemName: Vocab.categoryIcon(card.category), size: 40)
                    Text(card.typeName).font(.body.weight(.semibold))
                    Spacer()
                    statusBadge
                }
            }
            AEChipRow {
                AEBadge(text: Self.ageText(card.ageYears),
                        color: .secondary)
                AEBadge(text: "cond \(Format.percent(card.condition))",
                        color: card.condition > 0.8 ? AETheme.positive : AETheme.caution)
                switch card.ownershipDescription {
                case .owned(let book):
                    AEBadge(text: "owned · \(Format.money(book))", color: AETheme.owned)
                case .leased(let rate, _):
                    AEBadge(text: "lease \(Format.money(rate))/mo", color: AETheme.leased)
                }
                if card.assignedRoute == nil, card.status.isActive {
                    AEBadge(text: "idle", color: AETheme.caution, icon: "pause")
                }
            }
        }
        .padding(.vertical, 2)
        // The chips are shorthand for the eye — "12y", "cond 85%", "/mo" —
        // and VoiceOver read them letter for letter. The row says the same
        // facts in words.
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityText)
    }

    private var accessibilityText: String {
        var parts = [card.typeName, spokenStatus, spokenAge,
                     "condition \(Format.percent(card.condition))"]
        switch card.ownershipDescription {
        case .owned(let book):
            parts.append("owned, book value \(Format.moneyAccessibility(book))")
        case .leased(let rate, _):
            parts.append("leased at \(Format.moneyAccessibility(rate)) a month")
        }
        if card.assignedRoute == nil, card.status.isActive {
            parts.append("idle")
        }
        return parts.joined(separator: ", ")
    }

    private var spokenStatus: String {
        switch card.status {
        case .active: "at \(card.location.raw)"
        case .ordered: "on order"
        case .inMaintenance: "in a maintenance check"
        }
    }

    /// Whole years, as the chip shows them — including "<1y".
    private var spokenAge: String {
        guard card.ageYears >= 1 else { return "less than a year old" }
        let years = Int(card.ageYears.rounded())
        return years == 1 ? "1 year old" : "\(years) years old"
    }

    @ViewBuilder
    private var statusBadge: some View {
        switch card.status {
        case .active:
            AEBadge(text: "at \(card.location.raw)", color: AETheme.positive)
        case .ordered:
            AEBadge(text: "on order", color: AETheme.accent, icon: "shippingbox")
        case .inMaintenance:
            AEBadge(text: "maintenance", color: AETheme.caution, icon: "wrench")
        }
    }
}

/// A way into an aircraft that names the tab to open on.
///
/// A bare `AircraftID` opens wherever the aircraft's state says (see
/// `AircraftDetailView.openingSection`). The fleet screen pushes this instead,
/// because its two entry points want different tabs whatever the state: the
/// list is the way into a cabin, the health board the way into a decision.
struct AircraftDetailLink: Hashable {
    let aircraftID: AircraftID
    let section: AircraftDetailSection
}

/// One aircraft, in full — including the reliability and hours Core has always
/// computed and no screen ever showed, and both destructive actions behind a
/// confirmation with the money attached.
struct AircraftDetailView: View {
    @Environment(GameController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    /// The aircraft this screen was opened for.
    private let openedFor: AircraftID
    /// Another of the fleet, chosen from "Change Aircraft". The list used to
    /// push a second detail screen *inside* its own sheet — a detail over a
    /// sheet over a detail, with Done closing only the top layer and the
    /// screen underneath still showing the old aircraft. Choosing now swaps
    /// this screen to the new one and closes the list.
    @State private var replacement: AircraftID?
    /// The aircraft on show; everything below reads this.
    private var aircraftID: AircraftID { replacement ?? openedFor }
    /// Whether the "where does it fly next" sheet is up. State rather than a
    /// `Menu`, because the menu was the wrong container for the decision —
    /// see `AssignRouteSheet`.
    @State private var assigning = false
    /// The tab on show. Nil until it has been chosen — by the caller, by the
    /// player, or on first appearance from the aircraft's state.
    @State private var section: AircraftDetailSection?
    @State private var changingAircraft = false
    @State private var configurationDraft: AircraftConfiguration?

    init(aircraftID: AircraftID, initialSection: AircraftDetailSection? = nil) {
        self.openedFor = aircraftID
        _section = State(initialValue: initialSection)
    }

    /// Where an aircraft opens when nobody named a tab. One with no route
    /// opens on Operations: choosing its route, selling it and returning it
    /// all live there, and the seat map is not what an idle aeroplane — a
    /// lease billing for nothing — needs first.
    static func openingSection(for card: FleetCardModel) -> AircraftDetailSection {
        card.assignedRoute == nil ? .operations : .cabin
    }

    var body: some View {
        ScrollView {
            if let snapshot = controller.snapshot,
               let player = snapshot.playerAirline,
               let catalog = controller.catalog,
               let card = controller.fleetCard(aircraftID),
               let spec = catalog.aircraftType(card.typeCode) {
                let shown = section ?? Self.openingSection(for: card)
                VStack(spacing: AETheme.spacingM) {
                    AircraftOverviewCard(card: card, spec: spec) {
                        changingAircraft = true
                    }
                    AircraftDetailTabs(selection: Binding(get: { shown },
                                                          set: { section = $0 }))
                    if shown != .operations, card.status.isActive, card.assignedRoute == nil {
                        idleNotice(card)
                    }
                    if let aircraft = snapshot.aircraft[aircraftID] {
                        switch shown {
                        case .cabin, .upgrades:
                            AircraftConfigurationEditor(aircraft: aircraft, spec: spec,
                                snapshot: snapshot, catalog: catalog, section: shown, draft: $configurationDraft)
                                .id(aircraftID)
                        case .operations:
                            assignment(card, snapshot: snapshot, player: player.id, catalog: catalog)
                            ownership(card, spec: spec, player: player.id, catalog: catalog)
                        case .condition:
                            condition(card, spec: spec)
                        case .history:
                            AircraftHistoryCard(aircraft: aircraft, snapshot: snapshot)
                            condition(card, spec: spec)
                        }
                    }
                }
                .frame(maxWidth: 920)
                .aePageInsets()
                // A changed aircraft is a new page: nothing a card below
                // held for the last one — a half-made decision, an open
                // confirmation — may carry over to this one.
                .id(aircraftID)
            } else {
                EmptyStateView(icon: "airplane.slash", title: "Aircraft gone",
                               message: "This aircraft is no longer in your fleet.")
                    .padding()
            }
        }
        .aeScreenBackground()
        .navigationTitle(controller.snapshot.flatMap { snapshot in
            controller.catalog.flatMap { catalog in
                snapshot.aircraft[aircraftID].flatMap { catalog.aircraftType($0.typeCode) }
            }
        // The model alone. An inline navigation title has room for about
        // twenty characters and "Pacifica PA-184 Current" is twenty-three, so
        // the bar read "Pacifica PA-184 Curr…" — the manufacturer pushed the
        // one word that distinguishes two variants off the end. The card
        // directly beneath carries the full name, in full.
        }.map(\.model) ?? "Aircraft")
        .navigationBarTitleDisplayMode(.inline)
        .aeTimeToolbar()
        // Chosen once, on the way in. Chosen on every render instead, an
        // idle aircraft given a route from Operations would jump to the
        // cabin under the player's finger the moment the route took.
        .onAppear {
            if section == nil, let card = controller.fleetCard(aircraftID) {
                section = Self.openingSection(for: card)
            }
        }
        .sheet(isPresented: $assigning) {
            AssignRouteSheet(aircraftID: aircraftID)
        }
        // A picker, not a second navigation: choosing a row swaps this screen
        // to that aircraft and closes the list.
        .sheet(isPresented: $changingAircraft) {
            NavigationStack {
                List(controller.fleetCards, id: \.id) { card in
                    Button {
                        change(to: card)
                    } label: {
                        changeAircraftRow(card)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                .navigationTitle("Change Aircraft")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { changingAircraft = false }
                    }
                }
            }
        }
    }

    /// Shows `card`'s aircraft here instead, on the tab an aircraft in its
    /// state opens on — what the pushed screen used to open on — with no
    /// unsaved cabin draft carried across from the last one.
    private func change(to card: FleetCardModel) {
        if card.id != aircraftID {
            configurationDraft = nil
            replacement = card.id == openedFor ? nil : card.id
            section = Self.openingSection(for: card)
        }
        changingAircraft = false
    }

    /// An idle aircraft opened on another tab — the fleet list opens the
    /// cabin — still says what it needs, and takes the player there.
    private func idleNotice(_ card: FleetCardModel) -> some View {
        Button { section = .operations } label: {
            HStack(spacing: AETheme.spacingS) {
                Label("Idle at \(card.location.raw). Choose its route in Operations.",
                      systemImage: "pause.circle.fill")
                    .font(AEType.secondary.weight(.medium))
                    .foregroundStyle(AETheme.caution)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(AETheme.mutedText)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.aePress)
        .accessibilityHint("Opens the Operations tab")
    }

    /// One row of the "Change Aircraft" list. Ten of one type used to be ten
    /// identical lines; where each one is, and which one is open, is what
    /// tells them apart.
    private func changeAircraftRow(_ card: FleetCardModel) -> some View {
        let isCurrent = card.id == aircraftID
        return HStack(spacing: AETheme.spacingS) {
            Image(systemName: Vocab.categoryIcon(card.category))
                .foregroundStyle(AETheme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.typeName)
                    .font(AEType.body.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(changeAircraftSubtitle(card))
                    .font(AEType.secondary)
                    .foregroundStyle(AETheme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: AETheme.spacingS)
            if isCurrent {
                Image(systemName: "checkmark")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(AETheme.accent)
                    .accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private func changeAircraftSubtitle(_ card: FleetCardModel) -> String {
        if let routeID = card.assignedRoute, let route = controller.snapshot?.routes[routeID] {
            return "\(route.origin.raw) – \(route.destination.raw) · \(route.dailyRoundTrips)×/day"
        }
        switch card.status {
        case .ordered(let deliveryAt):
            guard let startYear = controller.snapshot?.meta.startYear else { return "On order" }
            let date = GameCalendar.date(at: deliveryAt, startYear: startYear)
            return "On order · arrives \(Format.longDate(date))"
        case .inMaintenance:
            return "In a check at \(card.location.raw)"
        case .active:
            return "Idle at \(card.location.raw)"
        }
    }

    /// The on-order line, with the date. "Until it is delivered" left the
    /// player to find out when — for a new build, anything up to two years.
    private func onOrderLine(_ card: FleetCardModel, startYear: Int) -> String {
        guard case .ordered(let deliveryAt) = card.status else {
            return "On order — it cannot fly until it is delivered."
        }
        let date = GameCalendar.date(at: deliveryAt, startYear: startYear)
        return "On order — arrives \(Format.longDate(date)). It cannot fly until then."
    }

    private func assignment(_ card: FleetCardModel, snapshot: GameState,
                            player: AirlineID, catalog: ContentCatalog) -> some View {
        AECard(tint: card.assignedRoute == nil && card.status.isActive
               ? AETheme.caution.opacity(0.16) : nil) {
            VStack(alignment: .leading, spacing: AETheme.spacingS) {
                AESectionHeader(text: "Assignment", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                if let routeID = card.assignedRoute, let route = snapshot.routes[routeID] {
                    NavigationLink(value: routeID) {
                        HStack {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("\(route.origin.raw) – \(route.destination.raw)")
                                    .font(.subheadline.weight(.medium))
                                Text("\(route.dailyRoundTrips)×/day")
                                    .font(.caption)
                                    .foregroundStyle(AETheme.mutedText)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption).foregroundStyle(AETheme.mutedText)
                        }
                        .frame(minHeight: 44)
                    }
                    // Asked before it is offered: Core refuses an unassign
                    // while the aircraft is working a flight, which is most
                    // of an operating day, and the button used to find that
                    // out by being pressed.
                    let unassign = UnassignAircraftCommand(airline: player, aircraftID: card.id)
                    let unassignBlocked = controller.precheck(unassign)
                    // Frame inside the label, where the button hit-tests
                    // (APP-OPS-02).
                    Button {
                        controller.submit(unassign)
                    } label: {
                        Text("Unassign")
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.bordered)
                    .disabled(unassignBlocked != nil)
                    if let unassignBlocked {
                        Text(Rejections.present(unassignBlocked).inline)
                            .font(.caption2)
                            .foregroundStyle(AETheme.caution)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if card.status.isOnOrder {
                    Label(onOrderLine(card, startYear: snapshot.meta.startYear),
                          systemImage: "shippingbox")
                        .font(.subheadline)
                        .foregroundStyle(AETheme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    // An unassigned aircraft in a check used to be described
                    // as "idle", which reads as the player's fault and as
                    // something they could fix by finding it a route. It is
                    // neither: it is in the hangar because Core put it there.
                    // The route it flies next can still be chosen now, which
                    // is why the picker sits under both messages.
                    if card.status.isInMaintenance {
                        Label("In a maintenance check at \(card.location.raw). It can be given its next route now.",
                              systemImage: "wrench")
                            .font(AEType.body)
                            .foregroundStyle(AETheme.caution)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        Label("Idle at \(card.location.raw). It earns nothing here, and a leased aircraft still bills.",
                              systemImage: "pause.circle")
                            .font(AEType.body)
                            .foregroundStyle(AETheme.caution)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    routePicker(card, snapshot: snapshot, catalog: catalog)
                }
            }
        }
    }

    /// Where this aeroplane could go next (MASTER PROMPT 5 §23, §24).
    ///
    /// The old picker listed routes with no aircraft at all and nothing else.
    /// Two problems, in opposite directions. It offered routes this aircraft
    /// could not reach — no range check, no runway check — so the player
    /// picked one and Core refused the tap the app had just invited. And it
    /// hid every route that already had an aeroplane, although Core appends
    /// to `assignedAircraft` quite happily, so adding a second aircraft to a
    /// busy route was unreachable from the screen that owns the aircraft.
    ///
    /// Both lists now come from `assignmentCandidates`, which mirrors the
    /// command validator and is tested against it. Ineligible routes are
    /// shown, disabled, with the reason — a picker that silently omits them
    /// answers "why isn't my new route in this list?" with nothing.
    @ViewBuilder
    private func routePicker(_ card: FleetCardModel, snapshot: GameState,
                             catalog: ContentCatalog) -> some View {
        let candidates = snapshot.assignmentCandidates(forAircraft: card.id,
                                                       catalog: catalog)
        let eligible = candidates.filter(\.isEligible)
        let blocked = candidates.filter { !$0.isEligible }
        if candidates.isEmpty {
            Text("You have no routes yet. Open one, and this aircraft can fly it.")
                .font(AEType.secondary)
                .foregroundStyle(AETheme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            if !eligible.isEmpty {
                // A button to a sheet, not a `Menu`. The menu was a floating
                // panel that opened over the card it belonged to, clipped by
                // the card below, with two bare route codes in it and nothing
                // to compare them on — the fit note had to be crammed into
                // the same line because a menu row has nowhere else to put it
                // (tasks/BUGS.md BUG-059). Choosing where an aeroplane flies
                // next is the most consequential tap on this screen; it gets
                // a surface, not a popover.
                Button { assigning = true } label: {
                    Label(eligible.count == 1
                          ? "Assign to a route"
                          : "Choose one of \(eligible.count) routes",
                          systemImage: "arrow.triangle.branch")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.aePrimary)
                .padding(.top, AETheme.spacingXS)
                .accessibilityIdentifier("ae-aircraft-assign")
            }
            if !blocked.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(blocked, id: \.routeID) { candidate in
                        if let route = snapshot.routes[candidate.routeID],
                           let blocker = candidate.blocker {
                            HStack(spacing: AETheme.spacingXS) {
                                Text("\(route.origin.raw) – \(route.destination.raw)")
                                    .font(AEType.caption)
                                Text(Vocab.blocker(blocker, startYear: snapshot.meta.startYear))
                                    .font(AEType.caption)
                                    .foregroundStyle(AETheme.mutedText)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
    }

    private func condition(_ card: FleetCardModel, spec: AircraftTypeSpec) -> some View {
        AECard {
            VStack(alignment: .leading, spacing: AETheme.spacingS) {
                AESectionHeader(text: "Condition and history", systemImage: "wrench.and.screwdriver")
                // Two measures, two honest ranges, one component deciding the
                // colour from them. Written by hand these disagreed with each
                // other: 84% condition was green and 94% reliability was
                // orange, one row apart, which reads as "the better number is
                // the worse one" (BUG-059). Reliability really does live in a
                // higher band — an aeroplane that fails one departure in
                // twenty is a bad aeroplane — so it says so, by name.
                AEMeter(label: "Condition", value: card.condition,
                        good: 0.80, warn: 0.60)
                AEMeter(label: "Reliability", value: card.reliability,
                        good: 0.95, warn: 0.85)
                labelled("Age", "\(Format.decimal(card.ageYears, places: 1)) years")
                labelled("Flight hours",
                         Format.count(Int64(card.totalFlightHours.rounded())))
                labelled("Maintenance",
                         "\(Format.money(spec.maintenancePerFlightHour)) per flight hour")
                Text(card.condition < 0.7
                     ? "Condition this low means more delays and more time on the ground. Selling it while it still has value is a real option."
                     : "Condition falls with hours flown and is restored by scheduled maintenance.")
                    .font(.caption)
                    .foregroundStyle(AETheme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func ownership(_ card: FleetCardModel, spec: AircraftTypeSpec,
                           player: AirlineID, catalog: ContentCatalog) -> some View {
        let tuning = catalog.tuning.fleet
        // What a sale pays is Core's own number — the used-market price for
        // this age and condition, less the buy/sell spread — computed with
        // the function `SellAircraftCommand` calls. The dialog used to quote
        // the book value, which no sale ever pays: a sale comes in at least
        // a tenth below it, and far below for a worn airframe.
        let proceeds = FleetEconomics.saleValue(type: spec, ageYears: card.ageYears,
                                                condition: card.condition, tuning: tuning)
        // Likewise the return: Core charges this many months only while the
        // term still has months to run, and nothing once it has ended.
        let penaltyMonths = tuning.earlyLeaseReturnPenaltyMonths
        let penaltyWording = penaltyMonths == 1
            ? "one month's payment" : "\(penaltyMonths) months' payments"
        return AECard {
            VStack(alignment: .leading, spacing: AETheme.spacingS) {
                AESectionHeader(text: "Ownership", systemImage: "doc.text")
                switch card.ownershipDescription {
                case .owned(let book):
                    // A blank right-hand column in a card where every other
                    // row carries a number reads as missing data rather than
                    // as an answer.
                    labelled("Ownership", "Owned outright")
                    labelled("Book value", Format.money(book))
                    labelled("Sale value", Format.money(proceeds))
                    Text("A sale pays the used-market price for its age and condition, less a \(Format.percent(tuning.saleFriction)) spread — not the book value.")
                        .font(.caption)
                        .foregroundStyle(AETheme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                    destructive(
                        title: "Sell this aircraft?",
                        message: "You receive \(Format.money(proceeds)) and lose the airframe. This cannot be undone.",
                        confirmTitle: "Sell",
                        label: "Sell aircraft", icon: "banknote",
                        command: SellAircraftCommand(seller: player, aircraftID: card.id))
                case .leased(let rate, let months):
                    labelled("Leased", "\(Format.money(rate))/month")
                    labelled("Months remaining", "\(months)")
                    labelled("Committed", Format.money(rate * Int64(months)))
                    labelled("Return penalty",
                             months > 0 ? Format.money(rate * Int64(penaltyMonths)) : "None")
                    Text(months > 0
                         ? "Returning it before the term ends costs \(penaltyWording), and stops the monthly bill."
                         : "The term is complete: returning it costs nothing, and stops the monthly bill.")
                        .font(.caption)
                        .foregroundStyle(AETheme.mutedText)
                        .fixedSize(horizontal: false, vertical: true)
                    destructive(
                        title: "Return this aircraft?",
                        message: months > 0
                            ? "You pay \(Format.money(rate * Int64(penaltyMonths))) for returning it early, and stop paying \(Format.money(rate)) a month. This cannot be undone."
                            : "The term is complete, so there is no penalty. You stop paying \(Format.money(rate)) a month. This cannot be undone.",
                        confirmTitle: "Return",
                        label: "Return to lessor", icon: "arrow.uturn.left",
                        command: ReturnLeasedAircraftCommand(lessee: player,
                                                             aircraftID: card.id))
                }
            }
        }
    }

    private func destructive(title: String, message: String, confirmTitle: String,
                             label: String, icon: String,
                             command: any Command) -> some View {
        let blocked = controller.precheck(command)
        return VStack(alignment: .leading, spacing: AETheme.spacingXS) {
            ConfirmableButton(title: title, message: message,
                              confirmTitle: confirmTitle, role: .destructive,
                              action: {
                                  // `precheck` ran at render time and the
                                  // simulation has been advancing since, so
                                  // the refusal is real. Leaving the screen
                                  // on it would report the sale as done.
                                  if controller.submit(command) == nil { dismiss() }
                              }) {
                Label(label, systemImage: icon).frame(minHeight: 44)
            }
            .buttonStyle(.bordered)
            .tint(AETheme.negative)
            .disabled(blocked != nil)
            if let blocked {
                // The player-facing reading, with what to do about it —
                // Core's own sentence is written for the simulation.
                Text(Rejections.present(blocked).inline)
                    .font(.caption2)
                    .foregroundStyle(AETheme.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func labelled(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value).monospacedDigit()
        }
        .font(.subheadline)
    }
}

/// Where this aeroplane flies next.
///
/// This was a `Menu`: two route codes in a floating panel, opened over the
/// card that raised it and clipped by the card beneath, with each option's
/// fit note glued onto the end of its own label because a menu row has
/// nowhere else to put one (tasks/BUGS.md BUG-059). It is the most
/// consequential decision on the aircraft screen — an idle airframe still
/// bills — and it was being made in the container iOS reserves for "sort by".
///
/// A sheet, then, with the same information the map's route cards carry:
/// each route as a choice card that says what it flies today and what this
/// aircraft would bring to it, one selection at a time, and one primary
/// action at the bottom that stays put. Routes Core would refuse are listed
/// underneath with the reason, unpressable — a picker that silently omits
/// them answers "why isn't my new route here?" with nothing.
struct AssignRouteSheet: View {
    @Environment(GameController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    let aircraftID: AircraftID
    @State private var choice: RouteID?
    @State private var rejection: CommandRejection?

    var body: some View {
        NavigationStack {
            Group {
                if let snapshot = controller.snapshot,
                   let player = snapshot.playerAirline,
                   let catalog = controller.catalog {
                    content(snapshot: snapshot, player: player.id, catalog: catalog)
                } else {
                    LoadingState(message: "Loading your routes")
                }
            }
            .navigationTitle("Fly it where?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .aeSheetFeedback()
            .aeFeedback(.uiSelect, on: choice)
        }
    }

    @ViewBuilder
    private func content(snapshot: GameState, player: AirlineID,
                         catalog: ContentCatalog) -> some View {
        let candidates = snapshot.assignmentCandidates(forAircraft: aircraftID,
                                                       catalog: catalog)
        let eligible = candidates.filter(\.isEligible)
        let blocked = candidates.filter { !$0.isEligible }
        ScrollView {
            VStack(alignment: .leading, spacing: AETheme.spacingS) {
                ForEach(eligible, id: \.routeID) { candidate in
                    if let route = snapshot.routes[candidate.routeID] {
                        AEChoiceCard(isSelected: choice == candidate.routeID) {
                            choice = candidate.routeID
                        } content: {
                            routeSummary(route, note: candidate.note)
                        }
                        .accessibilityIdentifier("ae-assign-route")
                    }
                }
                if !blocked.isEmpty {
                    AESectionHeader(text: "Cannot fly these",
                                    systemImage: "exclamationmark.triangle")
                        .padding(.top, AETheme.spacingS)
                    ForEach(blocked, id: \.routeID) { candidate in
                        if let route = snapshot.routes[candidate.routeID],
                           let blocker = candidate.blocker {
                            AEPanel {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(route.origin.raw) – \(route.destination.raw)")
                                        .font(AEType.body.weight(.medium))
                                    Text(Vocab.blocker(blocker, startYear: snapshot.meta.startYear))
                                        .font(AEType.secondary)
                                        .foregroundStyle(AETheme.mutedText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .opacity(0.7)
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .padding(.horizontal, AETheme.spacingM)
            .padding(.top, AETheme.spacingS)
            .padding(.bottom, AETheme.spacingL)
        }
        .aeScreenBackground()
        .aeAnimation(AEMotion.selection, value: choice)
        .safeAreaInset(edge: .bottom) {
            commitBar(player: player)
        }
    }

    /// What the route is today, and what this aircraft would mean for it.
    private func routeSummary(_ route: Route, note: AssignmentCandidate.Note?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(route.origin.raw) – \(route.destination.raw)")
                .font(.headline)
            Text("\(route.dailyRoundTrips)×/day · \(Format.money(route.ticketPrice)) fare · \(Format.count(Int64(route.distanceKm))) km")
                .font(AEType.secondary)
                .foregroundStyle(AETheme.mutedText)
            if let text = Vocab.assignmentNote(note) {
                // The fit: the whole reason to prefer one route over another,
                // and the line the menu had to smuggle into a label. Coloured
                // by what the note *is* — `Vocab` already decides that, and a
                // caution rendered in the accent would read as a
                // recommendation.
                Text(text)
                    .font(AEType.caption)
                    .foregroundStyle(Vocab.assignmentNoteColor(note))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// One action, in one place, whatever the list is doing above it.
    private func commitBar(player: AirlineID) -> some View {
        VStack(alignment: .leading, spacing: AETheme.spacingXS) {
            if let rejection {
                // The player-facing reading: "Aircraft cannot reach", not
                // "MR180 range 2750 km < route 4100 km".
                Label(Rejections.present(rejection).summary, systemImage: "xmark.octagon")
                    .font(AEType.secondary)
                    .foregroundStyle(AETheme.negative)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button {
                guard let choice else { return }
                let command = AssignAircraftToRouteCommand(
                    airline: player, route: choice, aircraftID: aircraftID)
                // Stay on refusal and say why — the sheet is where the
                // decision was made, so it is where the answer belongs.
                if let refusal = controller.submit(command) {
                    rejection = refusal
                    controller.clearRejection()
                } else {
                    dismiss()
                }
            } label: {
                Label(choice == nil ? "Pick a route" : "Fly this route",
                      systemImage: "airplane.departure")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.aePrimary)
            .disabled(choice == nil)
            .accessibilityIdentifier("ae-assign-commit")
        }
        .padding(.horizontal, AETheme.spacingM)
        .padding(.vertical, AETheme.spacingS)
        .background(.bar)
    }
}

/// The aircraft market.
///
/// It used to show three prices and no balance, so the biggest financial
/// commitments in the game were one unguarded tap and a refusal the player
/// could not see because it was raised underneath this very sheet
/// (UIUX_FORENSIC_AUDIT UI-006). Now cash is on screen, every price says what
/// it leaves behind, unaffordable options are disabled with the reason, and
/// era-locked types explain themselves instead of showing nothing.
struct AircraftShopSheet: View {
    @Environment(GameController.self) private var controller
    @Environment(Entitlements.self) private var entitlements
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var usedAge = 8
    @State private var leaseTermMonths = 60
    @State private var sort: Sort = .recommended
    @State private var hidesLocked = true
    @State private var showingOptions = false
    @State private var showingNetworkDetails = false
    @State private var starterOpportunity: MarketOpportunity?
    @State private var selectedRouteID: RouteID?
    @State private var routeFocus: RouteFocus = .all
    @State private var acquisitionReceipt: String?
    @State private var assignmentPending: AircraftID?
    @State private var assignmentRoute: RouteID?
    @State private var acquiring = false
    // The market owns the transaction. List rows may be recycled while the
    // acquisition is reviewed; neither confirmation nor its receipt
    // should depend on a row staying mounted.
    private struct Acquisition {
        let facts: ShopDealFacts
        let deal: ShopDeal
        let routeID: RouteID?
    }
    @State private var requestedAcquisition: Acquisition?
    @State private var confirmingAcquisition = false
    @State private var pendingAcquisition: Acquisition?
    @State private var previousAircraft: Set<AircraftID> = []
    /// Kept as the refusal rather than its text, so the review panel can say
    /// it the way the rest of the app does (`Rejections`).
    @State private var acquisitionFailure: CommandRejection?
    @AccessibilityFocusState private var reviewHeadingFocused: Bool
    @AccessibilityFocusState private var acquisitionErrorFocused: Bool
    @AccessibilityFocusState private var focusedPurchase: AircraftTypeCode?
    private let isNavigationDestination: Bool

    init(routeID: RouteID? = nil, isNavigationDestination: Bool = false) {
        _selectedRouteID = State(initialValue: routeID)
        self.isNavigationDestination = isNavigationDestination
    }

    private enum RouteFocus: String, CaseIterable {
        case all, unassigned, capacity
        var title: String {
            switch self {
            case .all: "All routes"
            case .unassigned: "No aircraft"
            case .capacity: "More capacity"
            }
        }
    }
    /// Which way in is picked, per aircraft. Lives here because the picker
    /// and the commit button are separate List rows (see `ShopCommitButton`)
    /// that must see the same choice. Absent means the default, lease.
    @State private var deals: [AircraftTypeCode: ShopDeal] = [:]
    @State private var fitCache = FitRankCache()

    /// A memo of the "Best fit" order (APP-OPS-29). `aircraftFits` prices a
    /// demand pool for a route that has no observed demand yet, and the
    /// market asked for it on every pass of `body` — every tick, every
    /// scroll. Its answer moves with the route, its frequency, today's
    /// demand, the day and the era, so it is keyed on exactly those. A
    /// reference type for the reason `AirportBrowserView.RowCache` is one:
    /// filling it must not invalidate the render that filled it.
    @MainActor private final class FitRankCache {
        private struct Key: Equatable {
            let route: RouteID
            let frequency: Int
            let observedDemand: Int
            let day: Int64
            let era: Era
        }

        private var key: Key?
        private var ranks: [AircraftTypeCode: Int] = [:]

        func ranks(route: Route, day: Int64, era: Era,
                   build: () -> [AircraftTypeSpec]) -> [AircraftTypeCode: Int] {
            let wanted = Key(route: route.id, frequency: route.dailyRoundTrips,
                             observedDemand: route.demandOutboundToday + route.demandInboundToday,
                             day: day, era: era)
            if key == wanted { return ranks }
            ranks = Dictionary(uniqueKeysWithValues: build().enumerated().map { ($0.element.code, $0.offset) })
            key = wanted
            return ranks
        }
    }

    /// Fourteen types with seven attributes each, and no way to order them,
    /// was a catalogue rather than a market (UIUX_FORENSIC_AUDIT UI-017).
    enum Sort: String, CaseIterable, Hashable {
        case recommended, seats, range, efficiency, price

        var title: String {
            switch self {
            case .recommended: "Best fit"
            case .seats: "Seats"
            case .range: "Range"
            // "Fuel per seat" rendered as "Fuel per s…" in the segmented
            // control at default type size (seen in run 60's market frame) —
            // four segments share one row, and this was the longest.
            case .efficiency: "Fuel/seat"
            case .price: "Price"
            }
        }
    }

    var body: some View {
        Group {
            if isNavigationDestination {
                marketContent
            } else {
                NavigationStack { marketContent }
            }
        }
        .onChange(of: confirmingAcquisition) { _, value in
            #if DEBUG
            Logger(subsystem: "com.airlineempire.presentation", category: "market")
                .notice("Market confirmation requested: \(value)")
            #endif
        }
        .onDisappear {
            #if DEBUG
            Logger(subsystem: "com.airlineempire.presentation", category: "market")
                .notice("Market disappeared; confirming: \(confirmingAcquisition), acquiring: \(acquiring)")
            #endif
        }
        .onChange(of: controller.snapshot?.orderedAircraftIDs) {
            guard let request = pendingAcquisition,
                  let aircraft = controller.snapshot?.fleet(of: request.facts.player).first(where: {
                      !previousAircraft.contains($0.id) && $0.typeCode == request.facts.spec.code
                  }) else { return }
            pendingAcquisition = nil
            acquiring = false
            completeAcquisition(aircraftID: aircraft.id, routeID: request.routeID)
        }
        // A purchase or assignment that neither lands nor is refused — the
        // session went away, or the refusal equalled one never cleared —
        // left the market disabled with Done disabled too, and no way out
        // but force-quitting (APP-OPS-06). After a few seconds the controls
        // come back with the reason.
        .task(id: acquiring) {
            guard acquiring else { return }
            do { try await Task.sleep(for: Rejections.confirmationTimeout) } catch { return }
            guard acquiring else { return }
            acquiring = false
            if let request = pendingAcquisition {
                pendingAcquisition = nil
                requestedAcquisition = request
                confirmingAcquisition = true
                acquisitionFailure = Rejections.notConfirmed
            }
        }
        .task(id: assignmentPending) {
            guard assignmentPending != nil else { return }
            do { try await Task.sleep(for: Rejections.confirmationTimeout) } catch { return }
            guard assignmentPending != nil else { return }
            assignmentPending = nil
            acquisitionReceipt = "Aircraft acquired. The route assignment was not confirmed — the aircraft is in your fleet, and can be assigned from its own screen."
        }
    }

    private var showsAcquisitionPanel: Bool {
        (confirmingAcquisition && requestedAcquisition != nil) || acquisitionReceipt != nil
    }

    private var marketList: some View {
        Group {
            if let catalog = controller.catalog,
               let snapshot = controller.snapshot,
               let player = snapshot.playerAirline {
                let fleetTypes = catalog.orderedAircraftTypeCodes.compactMap { catalog.aircraftTypes[$0] }
                let limits = (seats: fleetTypes.map(\.seats).max() ?? 1,
                              range: fleetTypes.map(\.rangeKm).max() ?? 1)
                let availableTypes = types(catalog: catalog, snapshot: snapshot)
                // The comparison panel scrolls the list to the aircraft it
                // names, so the shortlist is a way in rather than a second
                // catalogue beside the first.
                ScrollViewReader { proxy in
                List {
                    Section {
                        FirstFlightProgress()
                        VStack(alignment: .leading, spacing: AETheme.spacingS) {
                            wallet(snapshot: snapshot, player: player.id)
                            Divider()
                            Button { showingOptions.toggle() } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "slider.horizontal.3")
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("Filters and purchase terms").font(.subheadline.weight(.semibold))
                                        Text("\(sort.title) \u{00B7} used \(usedAge)y \u{00B7} lease \(leaseTermMonths) months")
                                            .font(.caption).foregroundStyle(AETheme.mutedText)
                                    }
                                    Spacer(minLength: 8)
                                    Image(systemName: showingOptions ? "chevron.up" : "chevron.down")
                                        .font(.caption.weight(.semibold))
                                }
                                .frame(minHeight: 44)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.aePress)
                            .accessibilityIdentifier("ae-market-options")
                            .accessibilityValue(showingOptions ? "Expanded" : "Collapsed")
                        }
                        .listRowBackground(marketCardSurface)

                    }
                    if !snapshot.routes(of: player.id).isEmpty {
                        Section {
                            VStack(alignment: .leading, spacing: AETheme.spacingS) {
                                routePicker(snapshot: snapshot, catalog: catalog, player: player.id)
                                if let route = selectedRouteID.flatMap({ snapshot.routes[$0] }) {
                                    Text("Leased and used aircraft are assigned to \(route.origin.raw)\u{2013}\(route.destination.raw). New aircraft need delivery first.")
                                        .font(.caption).foregroundStyle(AETheme.mutedText)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                DisclosureGroup("Route matching", isExpanded: $showingNetworkDetails) {
                                    // Do not build demand analysis while its disclosure is closed.
                                    if showingNetworkDetails {
                                        // Once per pass: both branches below
                                        // asked Core for the same answer.
                                        let needs = snapshot.fleetNeeds(catalog: catalog)
                                        VStack(alignment: .leading, spacing: AETheme.spacingS) {
                                            PlanningFilters(options: RouteFocus.allCases.map {
                                                PlanningFilterOption(value: $0, title: $0.title,
                                                    symbol: $0 == .unassigned ? "airplane" : "point.topleft.down.to.point.bottomright.curvepath")
                                            }, selection: $routeFocus)
                                            if let route = selectedRouteID.flatMap({ snapshot.routes[$0] }) {
                                                Text("Ranked by range, runway fit and demand, then lease cost. New routes use estimated demand.")
                                                    .font(.caption).foregroundStyle(AETheme.mutedText)
                                                if let need = needs.first(where: { $0.routeID == route.id }) {
                                                    Text(needDescription(need))
                                                        .font(.caption).foregroundStyle(AETheme.caution)
                                                }
                                            } else if let need = needs.first,
                                                      let route = snapshot.routes[need.routeID] {
                                                Button {
                                                    selectedRouteID = route.id
                                                } label: {
                                                    Label("Match aircraft to \(route.origin.raw)\u{2013}\(route.destination.raw)", systemImage: "sparkles")
                                                }
                                                .buttonStyle(.borderless)
                                                .frame(minHeight: 44)
                                            }
                                        }
                                        .padding(.top, AETheme.spacingS)
                                    }
                                }
                                .font(.subheadline)
                                .frame(minHeight: 44)
                                .accessibilityIdentifier("ae-market-network-details")
                            }
                            .listRowBackground(marketCardSurface)
                        }
                    }
                    if let route = selectedRouteID.flatMap({ snapshot.routes[$0] }),
                       let comparison = controller.aircraftMarketComparison(for: route.id),
                       !comparison.candidates.isEmpty {
                        Section {
                            comparisonPanel(comparison, proxy: proxy)
                                .listRowBackground(marketCardSurface)
                        }
                    }
                    if let market = starterOpportunity,
                       let code = market.bestAirframe,
                       let spec = catalog.aircraftTypes[code] {
                        Section("A first route to build around") {
                            Text("\(spec.model) for \(market.origin.raw) to \(market.destination.raw)")
                                .font(.headline)
                            Text("Estimated \(market.monthlyAfterAirframe.compact)/month after lease and route payroll, before airline overhead. Start with two daily round trips and review the actual results before expanding.")
                                .font(.caption)
                                .foregroundStyle(AETheme.mutedText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if showingOptions {
                        Section("Show") {
                            Picker("Sort", selection: $sort) {
                                ForEach(Sort.allCases, id: \.self) { option in
                                    Text(option.title).tag(option)
                                }
                            }
                            .pickerStyle(.menu)
                            Toggle("Hide what this era cannot buy", isOn: $hidesLocked)
                        }
                        Section("Terms") {
                            Stepper("Used aircraft age: \(usedAge) \(usedAge == 1 ? "year" : "years")",
                                    value: $usedAge,
                                    in: 1...catalog.tuning.fleet.maxUsedPurchaseAgeYears)
                                .frame(minHeight: 44)
                            Stepper("Lease term: \(leaseTermMonths) months",
                                    value: $leaseTermMonths, in: 12...120, step: 12)
                                .frame(minHeight: 44)
                        }
                    }
                    if availableTypes.isEmpty {
                        Section {
                            Text("No available aircraft fit this route's range and runways.")
                            Button("Browse all aircraft") { selectedRouteID = nil }
                        }
                    }
                    ForEach(availableTypes, id: \.code) { spec in
                        Section {
                            shopRow(spec, catalog: catalog, snapshot: snapshot,
                                    player: player.id, limits: limits)
                                // The comparison panel scrolls here by type.
                                .id(spec.code)
                                .listRowBackground(marketCardSurface)
                                .listRowSeparator(.hidden)                            // The commit is its own row on purpose: a row
                            // whose only button is default-styled makes
                            // the whole row the tap target (the pattern
                            // every working control in this sheet uses).
                            if !locked(spec, snapshot: snapshot) {
                                ShopCommitButton(
                                    facts: facts(spec, catalog: catalog,
                                                 snapshot: snapshot,
                                                 player: player.id),
                                    deal: deals[spec.code] ?? .lease,
                                    focus: $focusedPurchase,
                                    onRequest: { facts, deal in
                                        let request = Acquisition(facts: facts, deal: deal,
                                                                  routeID: selectedRouteID)
                                        if controller.preferences.confirmDestructive {
                                            acquisitionFailure = nil
                                            requestedAcquisition = request
                                            confirmingAcquisition = true
                                        } else {
                                            commit(request)
                                        }
                                    })
                                .listRowBackground(marketCardSurface)
                                .listRowSeparator(.hidden)
                                .listRowInsets(EdgeInsets(top: 0, leading: 20,
                                                          bottom: 16, trailing: 20))
                            }
                        }
                    }
                }
                .accessibilityIdentifier("ae-market-list")
                .opacity(showsAcquisitionPanel ? 0 : 1)
                .allowsHitTesting(!showsAcquisitionPanel)
                .accessibilityHidden(showsAcquisitionPanel)
                }
            } else {
                LoadingState(message: "Loading the market")
            }
        }
    }

    private var marketContent: some View {
        ZStack {
            // Keep the list mounted so Cancel restores its exact scroll position.
            marketList
            if confirmingAcquisition, let request = requestedAcquisition {
                acquisitionReview(request)
                    .transition(.opacity)
            } else if let receipt = acquisitionReceipt {
                acquisitionReceiptPanel(receipt)
                    .transition(.opacity)
            }
        }
        .aeAnimation(.easeOut(duration: 0.16), value: showsAcquisitionPanel)
        .listStyle(.insetGrouped)
        .listSectionSpacing(AETheme.spacingM)
        .aeScreenBackground()
        .navigationTitle("Aircraft market")
        .navigationBarBackButtonHidden(isNavigationDestination)
        // EXP-06: at accessibility type sizes the run-84/85 frames showed
        // scrolled card text bleeding through the header band above
        // "Done / Aircraft market" with nothing separating the layers.
        // An always-on bar background is the smallest honest fix: the
        // header is a boundary, so it gets a surface — not a decorative
        // gradient.
        // Thick, because run 95's XXL frame showed card text still
        // legible through the default material. Visible alone was not a
        // boundary.
        .toolbarBackground(.thickMaterial, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        // Buying an aircraft is the most expensive thing a player does.
        // The sheet says so on the way in and out; the purchase itself is
        // voiced by `aircraftOrdered`/`aircraftDelivered` from Core.
        .aeSheetFeedback()
        .onAppear {
            guard let state = controller.snapshot, let player = state.playerAirline,
                  state.fleet(of: player.id).isEmpty, state.routes(of: player.id).isEmpty,
                  let catalog = controller.catalog else { return }
            let access = ContentAccess(isPro: controller.eraCeiling == .empire)
            let airports = access.servableAirports(home: player.homeAirport, catalog: catalog)
            starterOpportunity = state.marketOpportunities(catalog: catalog, limit: catalog.orderedAirportCodes.count)
                .first { $0.origin == player.homeAirport && $0.paysForItsAirframe
                    && airports.contains($0.destination) }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: assignedRoute) {
            if let aircraftID = assignmentPending, assignedRoute == assignmentRoute {
                assignmentPending = nil
                if let aircraft = controller.snapshot?.aircraft[aircraftID] {
                    announce(aircraft, flying: assignmentRoute)
                }
                dismiss()
            }
        }
        .onChange(of: controller.lastRejection) {
            if let request = pendingAcquisition, let failure = controller.lastRejection {
                pendingAcquisition = nil
                acquiring = false
                requestedAcquisition = request
                confirmingAcquisition = true
                acquisitionFailure = failure
                controller.clearRejection()
                return
            }
            guard assignmentPending != nil, let failure = controller.lastRejection else { return }
            assignmentPending = nil
            acquisitionReceipt = "Aircraft acquired. Assignment could not finish: \(Rejections.present(failure).inline)"
            controller.clearRejection()
        }
        .disabled(acquiring || assignmentPending != nil)
        .interactiveDismissDisabled(acquiring || assignmentPending != nil || showsAcquisitionPanel)
        .overlay {
            if acquiring || assignmentPending != nil {
                ProgressView(assignmentPending != nil ? "Assigning aircraft…" : "Completing acquisition…")
                    .padding(24)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            }
        }
        .onChange(of: routeFocus) {
            guard let state = controller.snapshot, let catalog = controller.catalog,
                  let player = state.playerAirline else { return }
            let routes = focusedRoutes(snapshot: state, catalog: catalog, player: player.id)
            if !routes.contains(where: { $0.id == selectedRouteID }) {
                selectedRouteID = routes.first?.id
            }
        }
        .toolbar {
            if !showsAcquisitionPanel {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .disabled(acquiring || assignmentPending != nil)
                }
            }
        }
    }

    private func acquisitionReview(_ request: Acquisition) -> some View {
        // The wallet as it is now, not as it was when the CTA was tapped:
        // with the clock running, "leaving $X" froze while the cash moved
        // and could disagree with the live check that disables the button
        // (APP-OPS-10). The balance moves, and so does the clock a lease's
        // signing charge is worked out from; the terms were fixed when the
        // review opened.
        let liveFacts = controller.snapshot.map {
            request.facts.with(cash: $0.ledger.balance(of: request.facts.player),
                               now: $0.clock.now)
        } ?? request.facts
        let blocked = controller.precheck(request.facts.command(for: request.deal))
        return ScrollView {
            VStack(alignment: .leading, spacing: AETheme.spacingL) {
                Image(systemName: "airplane.circle.fill")
                    .font(.system(size: 48)).foregroundStyle(AETheme.accent)
                    .accessibilityHidden(true)
                Text("\(request.facts.confirmWord(for: request.deal))?")
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($reviewHeadingFocused)
                AECard {
                    VStack(alignment: .leading, spacing: AETheme.spacingM) {
                        Text("\(request.facts.spec.manufacturer) \(request.facts.spec.model)")
                            .font(.title2.weight(.semibold))
                        if let route = request.routeID.flatMap({ controller.snapshot?.routes[$0] }) {
                            Label("\(route.origin.raw) to \(route.destination.raw)", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                                .font(.subheadline).foregroundStyle(AETheme.mutedText)
                        }
                        Divider()
                        Text(liveFacts.dialogMessage(for: request.deal))
                            .font(.body).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let failure = acquisitionFailure ?? blocked {
                    Text(Rejections.present(failure).summary)
                        .foregroundStyle(AETheme.caution)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityFocused($acquisitionErrorFocused)
                        .onAppear { acquisitionErrorFocused = true }
                }
            }
            .aePageInsets()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: AETheme.spacingS) {
                Button { commit(request) } label: {
                    Text(request.facts.confirmWord(for: request.deal))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                    .buttonStyle(.aePrimary)
                    .accessibilityIdentifier("ae-confirm-action")
                    .disabled(blocked != nil)
                Button {
                    requestedAcquisition = nil
                    confirmingAcquisition = false
                    acquisitionFailure = nil
                    focusedPurchase = request.facts.spec.code
                } label: {
                    Text("Cancel")
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.aeSecondary)
                .accessibilityIdentifier("ae-confirm-cancel")
            }
            .padding(AETheme.spacingM)
            .background(AETheme.canvas)
        }
        .aeScreenBackground()
        .onAppear { reviewHeadingFocused = true }
    }

    private func acquisitionReceiptPanel(_ receipt: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: AETheme.spacingL) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 48)).foregroundStyle(AETheme.positive)
                    .accessibilityHidden(true)
                Text("Aircraft acquired").font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($reviewHeadingFocused)
                AECard { Text(receipt).fixedSize(horizontal: false, vertical: true) }
            }
            .aePageInsets()
        }
        .safeAreaInset(edge: .bottom) {
            Button { dismiss() } label: {
                Text("Done").frame(maxWidth: .infinity, minHeight: 44)
                    .contentShape(Rectangle())
            }.buttonStyle(.aePrimary)
                .padding(AETheme.spacingM).background(AETheme.canvas)
        }
        .aeScreenBackground()
        .onAppear { reviewHeadingFocused = true }
    }

    private func commit(_ request: Acquisition) {
        guard !acquiring, assignmentPending == nil else { return }
        #if DEBUG
        Logger(subsystem: "com.airlineempire.presentation", category: "market")
            .notice("Market acquisition accepted")
        #endif
        previousAircraft = Set(controller.snapshot?.fleet(of: request.facts.player).map(\.id) ?? [])
        // Cleared first, so this purchase's refusal always reads as a change
        // in `lastRejection`: one equal to an earlier refusal left set
        // behind the sheet fired no `onChange` (APP-OPS-06).
        controller.clearRejection()
        if let rejection = controller.submit(request.facts.command(for: request.deal)) {
            requestedAcquisition = request
            confirmingAcquisition = true
            acquisitionFailure = rejection
            controller.clearRejection()
        } else {
            requestedAcquisition = nil
            confirmingAcquisition = false
            pendingAcquisition = request
            acquiring = true
            acquisitionFailure = nil
        }
    }

    /// The market, ordered the way the player asked and filtered to what they
    /// can actually act on.
    private func types(catalog: ContentCatalog,
                       snapshot: GameState) -> [AircraftTypeSpec] {
        let allowed = min(snapshot.progression.era, controller.eraCeiling).allowedCategories
        let specs = catalog.orderedAircraftTypeCodes
            .compactMap { catalog.aircraftTypes[$0] }
            .filter { !hidesLocked || allowed.contains($0.category) }
            .filter { spec in
                guard let route = selectedRouteID.flatMap({ snapshot.routes[$0] }) else { return true }
                return catalog.routeEligibility(from: route.origin, to: route.destination,
                    aircraftRangeKm: spec.rangeKm,
                    aircraftRunwayRequirement: spec.runwayRequirement).isEmpty
            }
        switch sort {
        case .recommended:
            if let route = selectedRouteID.flatMap({ snapshot.routes[$0] }) {
                let era = min(snapshot.progression.era, controller.eraCeiling)
                let ranks = fitCache.ranks(route: route, day: snapshot.clock.now.dayIndex, era: era) {
                    snapshot.aircraftFits(route: route, catalog: catalog, era: era)
                }
                return specs.sorted {
                    let a = ranks[$0.code] ?? Int.max, b = ranks[$1.code] ?? Int.max
                    return a == b ? $0.code.raw < $1.code.raw : a < b
                }
            }
            let recommended = starterOpportunity?.bestAirframe
            return specs.sorted {
                if ($0.code == recommended) != ($1.code == recommended) { return $0.code == recommended }
                if $0.listPrice != $1.listPrice { return $0.listPrice < $1.listPrice }
                return $0.code.raw < $1.code.raw
            }
        case .seats:
            return specs.sorted { $0.seats > $1.seats }
        case .range:
            return specs.sorted { $0.rangeKm > $1.rangeKm }
        case .efficiency:
            // Burn per seat is the number that actually decides a fleet, and
            // it was nowhere in the app.
            return specs.sorted {
                $0.fuelBurnKgPerKm / Double($0.seats)
                    < $1.fuelBurnKgPerKm / Double($1.seats)
            }
        case .price:
            return specs.sorted { $0.listPrice.cents < $1.listPrice.cents }
        }
    }

    private func focusedRoutes(snapshot: GameState, catalog: ContentCatalog,
                               player: AirlineID) -> [Route] {
        let routes = snapshot.routes(of: player).sorted { $0.id < $1.id }
        // Browsing all routes needs no capacity/demand model. This is the
        // default market state and is also evaluated while its list scrolls.
        guard routeFocus != .all else { return routes }
        let needs = snapshot.fleetNeeds(catalog: catalog)
        return routes.filter { route in
            switch routeFocus {
            case .all: true
            case .unassigned: needs.contains { $0.routeID == route.id && $0.reason == .unassigned }
            case .capacity: needs.contains { $0.routeID == route.id && $0.reason != .unassigned }
            }
        }
    }

    /// The shortlist, for one route, holding route, fare and frequency still.
    ///
    /// Every type's number is the same arithmetic the simulation flies —
    /// `CompetitorAISystem.airframeDayEstimate` on the demand engine's own
    /// allocation, with the incumbents actually on the pair in the way — so
    /// two candidates differ only by the airframe. The panel is deliberately
    /// not a profit forecast: it is a month of the route's operating result
    /// after the airframe's lease, its crew and the route payroll, before
    /// airline overhead, exactly the figure `MarketOpportunity` carries.
    @ViewBuilder
    private func comparisonPanel(_ comparison: AircraftMarketComparison,
                                 proxy: ScrollViewProxy) -> some View {
        VStack(alignment: .leading, spacing: AETheme.spacingM) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Compare on \(comparison.origin.raw)–\(comparison.destination.raw)")
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                Text("\(Format.count(Int64(comparison.distanceKm))) km \u{00B7} "
                     + "\(Format.money(comparison.fare)) fare \u{00B7} "
                     + "\(comparison.dailyRoundTrips)\u{00D7}/day held still")
                    .font(.caption).foregroundStyle(AETheme.mutedText)
                Text(comparison.marketDemandToday > 0
                     ? "\(Format.count(Int64(comparison.marketDemandToday))) passengers a day want this pair; \(Format.count(Int64(comparison.demandToday))) fly with you today."
                     : "No passengers are allocated to this pair today yet.")
                    .font(.caption).foregroundStyle(AETheme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(Array(comparison.shortlist.enumerated()), id: \.element.id) { index, candidate in
                Button {
                    focusedPurchase = candidate.spec.code
                    // A jump rather than a glide under Reduce Motion: a long
                    // scroll is exactly the movement the setting is for.
                    withAnimation(reduceMotion ? nil : AEMotion.selection) {
                        proxy.scrollTo(candidate.spec.code, anchor: .top)
                    }
                } label: {
                    comparisonRow(candidate, isBest: index == 0,
                                  frequency: comparison.dailyRoundTrips)
                }
                .buttonStyle(.borderless)
                .accessibilityIdentifier("ae-aircraft-comparison-row")
                .accessibilityLabel(comparisonLabel(candidate,
                                                    frequency: comparison.dailyRoundTrips))
                .accessibilityHint("Opens this aircraft's purchase terms")
            }
            if comparison.candidates.count > comparison.shortlist.count {
                Text("\(comparison.shortlist.count) of \(comparison.candidates.count) types this era can buy, best result first.")
                    .font(.caption2).foregroundStyle(AETheme.mutedText)
            }
        }
        // `.contain`, not `.combine`: the panel's own identifier must not
        // overwrite the rows' (run 35136273799).
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("ae-aircraft-comparison")
    }

    private func comparisonRow(_ candidate: AircraftMarketComparison.Candidate,
                               isBest: Bool, frequency: Int) -> some View {
        let tint = candidate.monthlyAfterAirframe > .zero
            ? AETheme.positive
            : candidate.monthlyAfterAirframe < .zero ? AETheme.negative : AETheme.mutedText
        return Group {
            if typeSize.isAccessibilitySize {
                // The money shares the row only while both columns fit; at
                // accessibility sizes a 50/50 split left the model name a
                // couple of characters wide.
                VStack(alignment: .leading, spacing: AETheme.spacingXS) {
                    comparisonIdentity(candidate, isBest: isBest, frequency: frequency)
                    comparisonMoney(candidate, tint: tint)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                HStack(alignment: .top, spacing: AETheme.spacingS) {
                    comparisonIdentity(candidate, isBest: isBest, frequency: frequency)
                    Spacer(minLength: AETheme.spacingS)
                    comparisonMoney(candidate, tint: tint)
                }
            }
        }
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }

    private func comparisonIdentity(_ candidate: AircraftMarketComparison.Candidate,
                                    isBest: Bool, frequency: Int) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: AETheme.spacingXS) {
                Text("\(candidate.spec.manufacturer) \(candidate.spec.model)")
                    .font(.subheadline.weight(.semibold))
                if isBest {
                    AEBadge(text: "best", color: AETheme.positive, icon: "checkmark")
                }
            }
            Text("\(candidate.spec.seats) seats \u{00B7} "
                 + "\(Self.tripsText(candidate.tripsPerAircraft))\u{00D7}/day per aircraft"
                 + (candidate.coversFrequencyAlone
                    ? "" : " \u{00B7} needs \(candidate.aircraftNeeded) aircraft"))
                .font(.caption).foregroundStyle(AETheme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
            Text(comparisonFit(candidate, frequency: frequency))
                .font(.caption2).foregroundStyle(AETheme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func comparisonMoney(_ candidate: AircraftMarketComparison.Candidate,
                                 tint: Color) -> some View {
        VStack(alignment: .trailing, spacing: 1) {
            Text(Format.money(candidate.monthlyAfterAirframe))
                .font(.subheadline.weight(.bold)).monospacedDigit()
                .foregroundStyle(tint)
            Text("a month")
                .font(.caption2).foregroundStyle(AETheme.mutedText)
            Image(systemName: "chevron.down")
                .font(.caption2).foregroundStyle(AETheme.mutedText)
        }
    }

    /// One sentence per candidate, for VoiceOver: the model, the cabin, the
    /// fleet the schedule needs and the result — the same four facts the row
    /// draws.
    private func comparisonLabel(_ candidate: AircraftMarketComparison.Candidate,
                                 frequency: Int) -> String {
        let trips = frequency == 1 ? "1 round trip" : "\(frequency) round trips"
        return "\(candidate.spec.manufacturer) \(candidate.spec.model), "
            + "\(candidate.spec.seats) seats, "
            + (candidate.coversFrequencyAlone
               ? "one aircraft covers \(trips) a day, "
               : "needs \(candidate.aircraftNeeded) aircraft for \(trips) a day, ")
            + "\(Format.money(candidate.monthlyAfterAirframe)) a month after lease and payroll"
    }

    /// The one line that says why a type ranks where it does, in seats: the
    /// gap between what the route's frequency offers and what the pair wants.
    /// No profit is claimed here — the money is the number on the right.
    private func comparisonFit(_ candidate: AircraftMarketComparison.Candidate,
                               frequency: Int) -> String {
        if candidate.coversFrequencyAlone {
            return candidate.carriesTodayDemand
                ? "One aircraft flies \(frequency)\u{00D7}/day and the cabin covers the demand."
                : "One aircraft flies \(frequency)\u{00D7}/day; the cabin seats \(Format.count(Int64(candidate.frequencySeatsPerDay))) of \(Format.count(Int64(candidate.demandToday))) a day."
        }
        return "\(frequency)\u{00D7}/day takes \(candidate.aircraftNeeded) of this type; a single one flies \(Self.tripsText(candidate.tripsPerAircraft))\u{00D7}."
    }

    /// Round trips a day one aircraft flies, a fraction on long haul: "3",
    /// "0.5" — a two-day rotation flies every other day.
    private static func tripsText(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...2)))
    }

    private func routePicker(snapshot: GameState, catalog: ContentCatalog,
                             player: AirlineID) -> some View {
        let routes = focusedRoutes(snapshot: snapshot, catalog: catalog, player: player)
        return VStack(alignment: .leading, spacing: AETheme.spacingS) {
            Picker("Aircraft for", selection: $selectedRouteID) {
                Text("Browse all aircraft").tag(Optional<RouteID>.none)
                ForEach(routes, id: \.id) { route in
                    Text("\(route.origin.raw)–\(route.destination.raw)").tag(Optional(route.id))
                }
            }
            .accessibilityIdentifier("ae-market-route")
            if routes.isEmpty {
                Text("No routes match this filter. You can still browse the aircraft market.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func needDescription(_ need: RouteFleetNeed) -> String {
        switch need.reason {
        case .unassigned: "No aircraft assigned. Lease or buy used to put one to work now."
        case .frequency: "Your assigned fleet cannot cover the requested daily frequency. Aircraft in maintenance may also cause this gap."
        case .seats: "Today's demand exceeds scheduled capacity by \(need.dailySeatShortfall) \(need.dailySeatShortfall == 1 ? "seat" : "seats"). Consider a larger aircraft or increase frequency; adding aircraft alone may not increase flights."
        }
    }

    private var assignedRoute: RouteID? {
        guard let assignmentPending else { return nil }
        return controller.snapshot?.aircraft[assignmentPending]?.assignedRoute
    }

    private func completeAcquisition(aircraftID: AircraftID, routeID: RouteID?) {
        guard let state = controller.snapshot, let player = state.playerAirline,
              let acquired = state.aircraft[aircraftID] else {
            dismiss()
            return
        }
        guard let routeID else {
            // The market closes on success, as it always has — and used to
            // close without a word, so the first aircraft of a new airline
            // arrived to silence. The banner lands on the screen beneath.
            announce(acquired, flying: nil)
            dismiss()
            return
        }
        if case .ordered(let deliveryAt) = acquired.status {
            let date = GameCalendar.date(at: deliveryAt, startYear: state.meta.startYear)
            acquisitionReceipt = "Your new aircraft is on order and arrives \(Format.longDate(date)). Return to this route after delivery to assign it."
            return
        }
        controller.clearRejection()
        if let failure = controller.submit(AssignAircraftToRouteCommand(
            airline: player.id, route: routeID, aircraftID: acquired.id)) {
            controller.clearRejection()
            acquisitionReceipt = "The aircraft was acquired, but could not be assigned: \(Rejections.present(failure).inline) It is available in your fleet."
        } else {
            assignmentRoute = routeID
            assignmentPending = aircraftID
        }
    }

    /// The banner a finished acquisition leaves as the market closes: what
    /// arrived, and what it needs next. Only called once the aircraft is in
    /// the fleet — a refused or still-queued command never gets here.
    private func announce(_ aircraft: Aircraft, flying routeID: RouteID?) {
        guard let state = controller.snapshot,
              let spec = controller.catalog?.aircraftType(aircraft.typeCode) else { return }
        let title: String
        let detail: String
        if case .ordered(let deliveryAt) = aircraft.status {
            // A new build is a wait, not an aircraft: the date is the news.
            let date = GameCalendar.date(at: deliveryAt, startYear: state.meta.startYear)
            title = "Aircraft ordered"
            detail = "\(spec.model) arrives \(Format.longDate(date)). It cannot fly until then."
        } else {
            title = aircraft.ownership.isLeased ? "Aircraft leased" : "Aircraft bought"
            if let route = routeID.flatMap({ state.routes[$0] }) {
                detail = "\(spec.model) now flies \(route.origin.raw)–\(route.destination.raw)."
            } else {
                detail = "\(spec.model) is ready at \(aircraft.location.raw). Put it on a route to start earning."
            }
        }
        controller.celebrate(title: title, detail: detail, icon: "airplane.circle.fill")
    }

    private func wallet(snapshot: GameState, player: AirlineID) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text("Your cash").font(.caption).foregroundStyle(AETheme.mutedText)
                MoneyText(money: snapshot.ledger.balance(of: player))
                    .font(.title3.weight(.semibold))
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 1) {
                Text("Era").font(.caption).foregroundStyle(AETheme.mutedText)
                Text(Vocab.era(snapshot.progression.era))
                    .font(.subheadline.weight(.medium))
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var marketCardSurface: some View {
        LinearGradient(colors: [AETheme.surfaceHighlight, AETheme.cardBackground],
                       startPoint: .leading, endPoint: .trailing)
    }

    /// The silhouette, the name, and the lock — laid out by how much room
    /// the type size leaves.
    ///
    /// Side by side at normal sizes. At an accessibility size the name wraps
    /// to three lines and a vertically centred silhouette landed in the
    /// middle of the word, with the "later era" badge overlapping the last
    /// line (AE-033 audit §6.3) — so above that threshold the silhouette and
    /// the badge take their own row and the name gets the full width. Top
    /// alignment in the horizontal case for the same reason at one step down:
    /// a two-line name should hang off the top of the glyph, not straddle it.
    @ViewBuilder
    private func shopRowHeader(_ spec: AircraftTypeSpec,
                               locked: Bool, bestFor starterPair: String?) -> some View {
        // The silhouette, not a generic glyph. `AircraftShape` was written for
        // exactly this — its own doc comment says "a fleet row, a detail
        // header" — and until now only the map used the underlying path. A
        // regional jet and a widebody looked identical in the one screen where
        // telling them apart is the entire decision (MASTER PROMPT 4 §11).
        let silhouette = AEAircraftMedallion(category: spec.category,
                                              tint: locked ? .secondary : AETheme.accent,
                                              size: 58)
        let names = VStack(alignment: .leading, spacing: 1) {
            Text("\(spec.manufacturer) \(spec.model)")
                .font(AEType.body.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("ae-market-model-name")
            // The role, not the category. "Regional jet" is a taxonomy a
            // player has to already know; "Regional connector" is what the
            // aeroplane is bought to do (MASTER PROMPT 5 §10).
            Text(Vocab.role(spec.role))
                .font(AEType.secondary).foregroundStyle(AETheme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
            // The market already knew which aircraft the suggested first
            // route is best flown with — it sorts that one first — and said
            // so only by the order. The claim is Core's
            // (`MarketOpportunity.bestAirframe`), and names its route.
            if let starterPair {
                AEBadge(text: "Best for \(starterPair)", color: AETheme.positive,
                        icon: "star.fill")
                    .padding(.top, 2)
                    .accessibilityLabel("Best aircraft for the suggested first route, \(starterPair)")
            }
        }
        let badge = Group {
            if locked {
                AEBadge(text: "later era", color: .secondary, icon: "lock")
            }
        }

        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: AETheme.spacingS) {
                HStack(spacing: AETheme.spacingS) {
                    silhouette
                    Spacer()
                    badge
                }
                names
            }
        } else {
            HStack(alignment: .top, spacing: AETheme.spacingS) {
                silhouette
                names
                Spacer()
                badge
            }
        }
    }

    private func shopRow(_ spec: AircraftTypeSpec, catalog: ContentCatalog,
                         snapshot: GameState, player: AirlineID,
                         limits: (seats: Int, range: Int)) -> some View {
        let isLocked = locked(spec, snapshot: snapshot)
        // The bars are comparative against the whole catalogue, locked types
        // included: "184 of a possible 422 seats" is a fact about the world,
        // and the bars must not re-scale when the era filter flips.
        let maxSeats = limits.seats
        let maxRange = limits.range
        let starterPair: String? = starterOpportunity.flatMap { market in
            !isLocked && market.bestAirframe == spec.code
                ? Vocab.pair(market.origin, market.destination) : nil
        }
        let unlock = unlockEra(for: spec.category)
        // An era past the free tier's last is not reached by playing on:
        // only Pro opens it, and the row said "unlocks in the National era"
        // as though it were a wait. A Pro player's ceiling is the last era,
        // so this never shows for them.
        let needsPro = isLocked && !entitlements.isPro && unlock > controller.eraCeiling
        let proNote = needsPro ? " Part of Pro." : ""
        return VStack(alignment: .leading, spacing: AETheme.spacingS) {
            shopRowHeader(spec, locked: isLocked, bestFor: starterPair)
            // The spec as bars, not prose: three chips of digits made every
            // aircraft read the same, and comparing was the whole point of
            // the screen. A bar against the catalogue's best is legible at a
            // glance — the trading-card read.
            specBar("Seats", value: "\(spec.seats)", icon: "person.2.fill",
                    fraction: Double(spec.seats) / Double(max(maxSeats, 1)),
                    tint: AETheme.accent)
            specBar("Range", value: "\(Format.count(Int64(spec.rangeKm))) km",
                    icon: "arrow.left.and.right",
                    fraction: Double(spec.rangeKm) / Double(max(maxRange, 1)),
                    tint: AETheme.owned)
            if let band = catalog.seatEfficiency(of: spec) {
                specBar("Fuel/seat", value: Vocab.seatEfficiency(band),
                        icon: "fuelpump.fill",
                        fraction: efficiencyFraction(band),
                        tint: efficiencyTint(band))
            }
            // What it is for, and what that costs — the question a market
            // card exists to answer and the one the spec sheet never did.
            Text(Vocab.roleDetail(spec.role))
                .font(AEType.caption)
                .foregroundStyle(AETheme.mutedText)
                .fixedSize(horizontal: false, vertical: true)

            if !isLocked, selectedRouteID != nil {
                Label("Fits this route's range and runways", systemImage: "checkmark.circle")
                    .font(.caption).foregroundStyle(AETheme.positive)
                Text("Compare seats with demand. Best fit balances capacity, then monthly lease cost.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if isLocked {
                // A locked row used to show nothing at all, so the player
                // could not plan toward it.
                Text("Unlocks in the \(Vocab.era(unlock)) era. \(Vocab.eraDetail(unlock)).\(proNote)")
                    .font(.caption)
                    .foregroundStyle(AETheme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
                if needsPro {
                    // Borderless: it shares the row with the card's other
                    // content, and borderless is the style a List hit-tests
                    // per button rather than as the whole row.
                    Button {
                        entitlements.present(.eraCeiling)
                    } label: {
                        HStack(spacing: AETheme.spacingXS) {
                            ProBadge()
                            Text("See Pro")
                        }
                        .font(.caption.weight(.semibold))
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel("See Pro")
                    .accessibilityIdentifier("ae-market-see-pro")
                }
            } else {
                Divider().padding(.vertical, AETheme.spacingXS)
                ShopDealPicker(
                    facts: facts(spec, catalog: catalog, snapshot: snapshot,
                                 player: player),
                    deal: Binding(get: { deals[spec.code] ?? .lease },
                                  set: { deals[spec.code] = $0 }))
            }
        }
        .padding(.vertical, 10)

    }

    private func locked(_ spec: AircraftTypeSpec,
                        snapshot: GameState) -> Bool {
        !min(snapshot.progression.era, controller.eraCeiling).allowedCategories.contains(spec.category)
    }

    /// The shared per-aircraft facts both deal rows read.
    private func facts(_ spec: AircraftTypeSpec, catalog: ContentCatalog,
                       snapshot: GameState,
                       player: AirlineID) -> ShopDealFacts {
        ShopDealFacts(
            spec: spec, usedAge: usedAge, leaseTermMonths: leaseTermMonths,
            usedPrice: FleetEconomics.usedPrice(
                type: spec, ageYears: Double(usedAge),
                condition: FleetEconomics.usedMarketCondition(
                    ageYears: Double(usedAge), tuning: catalog.tuning.fleet),
                tuning: catalog.tuning.fleet),
            cash: snapshot.ledger.balance(of: player),
            player: player,
            leasePenaltyMonths: catalog.tuning.fleet.earlyLeaseReturnPenaltyMonths,
            now: snapshot.clock.now, startYear: snapshot.meta.startYear)
    }

    /// One spec line: name, a bar against the catalogue's best, the number.
    private func specBar(_ label: String, value: String, icon: String,
                         fraction: Double, tint: Color) -> some View {
        let symbol = Image(systemName: icon)
            .font(.caption2)
            .foregroundStyle(AETheme.mutedText)
            .fixedSize()
            .frame(minWidth: 16)
            .accessibilityHidden(true)
        let title = Text(label)
            .font(AEType.caption)
            .foregroundStyle(AETheme.mutedText)
        let amount = Text(value)
            .font(AEType.caption.weight(.medium)).monospacedDigit()
        let bar = Capsule()
            .fill(AETheme.cardBackground)
            .frame(height: 5)
            .overlay(alignment: .leading) {
                GeometryReader { geo in
                    Capsule()
                        .fill(tint.gradient)
                        .frame(width: geo.size.width
                               * min(max(fraction, 0.04), 1))
                }
            }
        return Group {
            if typeSize.isAccessibilitySize {
                // Long qualitative values need the card's width, not the
                // last column beside a scaled label and comparison bar.
                VStack(alignment: .leading, spacing: AETheme.spacingS) {
                    HStack(spacing: AETheme.spacingS) {
                        symbol
                        title
                    }
                    amount.fixedSize(horizontal: false, vertical: true)
                    bar
                }
                .padding(.vertical, 4)
            } else {
                HStack(spacing: AETheme.spacingS) {
                    symbol
                    title.frame(minWidth: 62, alignment: .leading).fixedSize()
                    bar
                    amount.frame(minWidth: 56, alignment: .trailing)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label), \(value)")
        .accessibilityIdentifier("ae-market-spec-\(label)")
    }

    /// The band as a bar. Ordinal, not measured — the band already threw the
    /// raw number away, and these fractions only have to keep its order.
    private func efficiencyFraction(_ band: SeatEfficiencyBand) -> Double {
        switch band {
        case .best: 1.0
        case .strong: 0.72
        case .moderate: 0.45
        case .thirsty: 0.22
        }
    }

    private func efficiencyTint(_ band: SeatEfficiencyBand) -> Color {
        switch band {
        case .best, .strong: AETheme.positive
        case .moderate: AETheme.caution
        case .thirsty: AETheme.negative
        }
    }

    /// The first era whose allowed categories include this one.
    private func unlockEra(for category: AircraftCategory) -> Era {
        Era.allCases.first { $0.allowedCategories.contains(category) } ?? .empire
    }
}

/// The deal: three ways to get the same aircraft, as one decision.
///
/// The previous market stacked "Buy new / Buy used / Lease" as three thin
/// text rows — three separate 44 pt taps for what is really one choice with
/// three answers, and the screen's own audit called it boring to buy from
/// (AE-034, run 86's frames). Now the ways in are *cards you pick between*:
/// tap a deal to try it on — the consequence line and the wallet bar answer
/// "then what?" before any commitment — and one full-width signature button
/// commits it. Picking is free and reversible; only the big button spends
/// money, which is also why it is the only control here that confirms.
///
/// Lease is the default everywhere because it is the game's own advice —
/// the onboarding checklist says "Leasing keeps cash free early on" — and
/// because the CTA then carries `ae-market-lease` from first render, which
/// the UI journeys scroll to.
enum ShopDeal: CaseIterable, Hashable { case new, used, lease }

/// Everything the deal views need to answer for one aircraft, in one place —
/// the picker and the commit button live in *different List rows* (see
/// `ShopCommitButton`) and must agree on every fact.
struct ShopDealFacts {
    let spec: AircraftTypeSpec
    let usedAge: Int
    let leaseTermMonths: Int
    let usedPrice: Money
    let cash: Money
    let player: AirlineID
    /// Months of payments Core charges for handing a lease back before its
    /// term ends (`FleetTuning.earlyLeaseReturnPenaltyMonths`).
    let leasePenaltyMonths: Int
    /// The game clock and start year, for what signing a lease costs now.
    let now: SimTime
    let startYear: Int

    /// The same deal against a different balance and clock — the review
    /// panel's "leaving $X" follows the live wallet (APP-OPS-10), and the
    /// lease's signing charge shrinks as the month runs on.
    func with(cash: Money, now: SimTime) -> ShopDealFacts {
        ShopDealFacts(spec: spec, usedAge: usedAge, leaseTermMonths: leaseTermMonths,
                      usedPrice: usedPrice, cash: cash, player: player,
                      leasePenaltyMonths: leasePenaltyMonths,
                      now: now, startYear: startYear)
    }

    /// What signing a lease charges right now, from Core's own arithmetic
    /// (`LeaseAircraftCommand.signingCharge`): the rest of the current
    /// month pro rata, with the term's full months billed from the 1st.
    /// Only a lease signed exactly at the start of a month pays a whole
    /// month, and that month is then the term's first (`paysFirstMonth`).
    /// Commands apply between ticks, so the boundary-tick case never applies.
    var leaseSigning: (charge: Money, paysFirstMonth: Bool) {
        LeaseAircraftCommand.signingCharge(monthlyRate: spec.leaseMonthly,
                                           at: now, startYear: startYear)
    }

    /// What leaves the bank today. For a lease that is the signing charge —
    /// the rest of this month, not a whole one — so it is the price the
    /// wallet bar and the confirmation subtract, like the others.
    func price(for option: ShopDeal) -> Money {
        switch option {
        case .new: spec.listPrice
        case .used: usedPrice
        case .lease: leaseSigning.charge
        }
    }

    /// The headline figure on the deal card, read with `subtitle(for:)`:
    /// a lease is shown at its monthly rate ("per month"), the others at
    /// what they cost today.
    func cardPrice(for option: ShopDeal) -> Money {
        switch option {
        case .lease: spec.leaseMonthly
        case .new, .used: price(for: option)
        }
    }

    func caption(for option: ShopDeal) -> String {
        switch option {
        case .new: "New"
        case .used: "Used \(usedAge)y"
        case .lease: "Lease"
        }
    }

    func subtitle(for option: ShopDeal) -> String {
        switch option {
        case .new: "in \(Format.days(spec.deliveryLeadDays))"
        case .used: "flies now"
        case .lease: "per month"
        }
    }

    func tint(for option: ShopDeal) -> Color {
        switch option {
        case .new: AETheme.accent
        case .used: AETheme.owned
        case .lease: AETheme.leased
        }
    }

    func consequenceIcon(for option: ShopDeal) -> String {
        switch option {
        case .new: "shippingbox.fill"
        case .used: "bolt.fill"
        case .lease: "calendar"
        }
    }

    func consequenceText(for option: ShopDeal) -> String {
        switch option {
        case .new:
            "Factory fresh, best condition — delivered in \(Format.days(spec.deliveryLeadDays))."
        case .used:
            "On the apron today, in used condition."
        case .lease:
            // Not "no cash down": signing pays for the rest of this month
            // (`LeaseAircraftCommand.signingCharge`), and the term's months
            // follow from the 1st.
            leaseSigning.paysFirstMonth
                ? "\(Format.money(spec.leaseMonthly))/month for a \(leaseTermMonths)-month term, the first due today."
                : "\(Format.money(spec.leaseMonthly))/month for a \(leaseTermMonths)-month term from the 1st, plus \(Format.money(leaseSigning.charge)) today for the rest of this month."
        }
    }

    func ctaTitle(for option: ShopDeal) -> String {
        switch option {
        case .new: "Order it new"
        case .used: "Buy it today"
        case .lease: "Sign the lease"
        }
    }

    /// The word the confirmation dialog leads with and confirms with. These
    /// are a UI-test contract ("Lease?" / "Lease", "Buy used (8y)?"); the
    /// friendlier verbs live on the button, not in the dialog.
    func confirmWord(for option: ShopDeal) -> String {
        switch option {
        case .new: "Buy new"
        case .used: "Buy used (\(usedAge)y)"
        case .lease: "Lease"
        }
    }

    func name(for option: ShopDeal) -> String {
        switch option {
        case .new: "buy-new"
        case .used: "buy-used"
        case .lease: "lease"
        }
    }

    func dialogMessage(for option: ShopDeal) -> String {
        let now = Format.money(price(for: option))
        let after = Format.money(cash - price(for: option))
        switch option {
        case .new:
            // The wait is the catch in buying new, and the confirmation
            // never mentioned it: the aircraft is paid for today and cannot
            // fly for months.
            return "\(now) now, leaving \(after). Delivery takes \(Format.days(spec.deliveryLeadDays)) — it cannot fly until then."
        case .used:
            return "\(now) now, leaving \(after)."
        case .lease:
            // The terms Core bills: the rest of this month pro rata at
            // signing (`LeaseAircraftCommand.signingCharge`), the term's
            // full months from the 1st, then month to month until the
            // aircraft is returned (`FleetBillingSystem`) — and the
            // early-return penalty as money rather than as "a penalty".
            let monthly = Format.money(spec.leaseMonthly)
            let penalty = Format.money(spec.leaseMonthly * Int64(leasePenaltyMonths))
            if leaseSigning.paysFirstMonth {
                return "First payment today: \(now), leaving \(after). The same each month until the \(leaseTermMonths)-month term is up, then month to month until you return it. Returning it before the term ends costs \(penalty)."
            }
            return "Today: \(now) for the rest of this month, leaving \(after). Then \(monthly) a month from the 1st for the \(leaseTermMonths)-month term, and month to month after that until you return it. Returning it before the term ends costs \(penalty)."
        }
    }

    func command(for option: ShopDeal) -> any Command {
        switch option {
        case .new:
            BuyNewAircraftCommand(buyer: player, type: spec.code)
        case .used:
            BuyUsedAircraftCommand(buyer: player, type: spec.code,
                                   ageYears: usedAge)
        case .lease:
            LeaseAircraftCommand(lessee: player, type: spec.code,
                                 termMonths: leaseTermMonths)
        }
    }
}

/// The three deal cards and the consequence line for the picked one.
struct ShopDealPicker: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    let facts: ShopDealFacts
    @Binding var deal: ShopDeal

    var body: some View {
        VStack(alignment: .leading, spacing: AETheme.spacingS) {
            if typeSize.isAccessibilitySize {
                // Three cards share a row only while their text fits; at
                // accessibility sizes each gets the full width.
                VStack(spacing: AETheme.spacingS) {
                    ForEach(ShopDeal.allCases, id: \.self) { card(for: $0) }
                }
            } else {
                HStack(spacing: AETheme.spacingS) {
                    ForEach(ShopDeal.allCases, id: \.self) { card(for: $0) }
                }
            }
            consequence
        }
        .aeAnimation(AEMotion.selection, value: deal)
        // Trying a deal on is a real decision the world should acknowledge,
        // quietly — the same select cue the rest of the app speaks.
        .aeFeedback(.uiSelect, on: deal)
    }

    private func card(for option: ShopDeal) -> some View {
        let selected = deal == option
        return Button {
            deal = option
        } label: {
            VStack(spacing: 2) {
                Text(facts.caption(for: option))
                    .font(.caption2.weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(selected ? facts.tint(for: option)
                                              : AETheme.mutedText)
                Text(Format.money(facts.cardPrice(for: option)))
                    .font(AEType.body.weight(.bold)).monospacedDigit()
                    .minimumScaleFactor(0.7)
                    .lineLimit(1)
                Text(facts.subtitle(for: option))
                    .font(.caption2)
                    .foregroundStyle(AETheme.mutedText)
            }
            .padding(.vertical, AETheme.spacingS)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: AETheme.cornerRadiusSmall,
                                 style: .continuous)
                    .fill(selected ? facts.tint(for: option).opacity(0.12)
                                   : AETheme.cardBackground.opacity(0.6)))
            .overlay(
                RoundedRectangle(cornerRadius: AETheme.cornerRadiusSmall,
                                 style: .continuous)
                    .strokeBorder(selected ? facts.tint(for: option)
                                           : Color.clear,
                                  lineWidth: 1.5))
            .contentShape(Rectangle())
        }
        // Borderless, not plain or default: several buttons share this List
        // row, and borderless is the style Lists hit-test per button.
        .buttonStyle(.borderless)
        .accessibilityIdentifier("ae-deal-\(facts.name(for: option))")
        .accessibilityLabel("\(facts.caption(for: option)), \(facts.spec.manufacturer) \(facts.spec.model), \(Format.money(facts.cardPrice(for: option))), \(facts.subtitle(for: option))")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// One line that answers "and then what?" for the selected deal, plus a
    /// wallet bar showing what stays in the bank. Every deal gets the bar:
    /// a lease takes the rest of this month at signing, and hiding the bar for it
    /// was what let the card claim "no cash down".
    @ViewBuilder
    private var consequence: some View {
        HStack(spacing: AETheme.spacingS - 2) {
            Image(systemName: facts.consequenceIcon(for: deal))
                .font(.caption)
                .foregroundStyle(facts.tint(for: deal))
                .accessibilityHidden(true)
            Text(facts.consequenceText(for: deal))
                .font(AEType.caption)
                .foregroundStyle(AETheme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
        if facts.cash.cents > 0 {
            let after = facts.cash - facts.price(for: deal)
            let fraction = Double(max(after.cents, 0)) / Double(facts.cash.cents)
            HStack(spacing: AETheme.spacingS) {
                Text("Bank after")
                    .font(.caption2)
                    .foregroundStyle(AETheme.mutedText)
                Capsule()
                    .fill(AETheme.cardBackground)
                    .frame(height: 5)
                    .overlay(alignment: .leading) {
                        GeometryReader { geo in
                            Capsule()
                                .fill((fraction < 0.15 ? AETheme.caution
                                                       : AETheme.positive).gradient)
                                .frame(width: geo.size.width
                                       * min(max(fraction, 0.02), 1))
                        }
                    }
                Text(Format.money(after))
                    .font(.caption2.weight(.medium)).monospacedDigit()
                    .foregroundStyle(after.cents < 0 ? AETheme.negative
                                                     : .primary)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Leaves \(Format.money(after)) in the bank")
        }
    }
}

/// The signature — deliberately its own List row.
///
/// Runs 88 and 90 photographed twenty-four synthetic taps landing inert on
/// a CTA that shared its row with the deal cards, across every button-style
/// arrangement tried. A row whose only button is default-styled is the one
/// List pattern where the *entire row* is the button's tap target — the
/// pattern every Toggle and Stepper row in this sheet already relies on —
/// so the commit lives alone in its row and cannot be missed, by a finger
/// or by the test runner.
struct ShopCommitButton: View {
    @Environment(GameController.self) private var controller

    let facts: ShopDealFacts
    let deal: ShopDeal
    let focus: AccessibilityFocusState<AircraftTypeCode?>.Binding
    let onRequest: (ShopDealFacts, ShopDeal) -> Void

    var body: some View {
        let command = facts.command(for: deal)
        let blocked = controller.precheck(command)
        VStack(alignment: .leading, spacing: 2) {
            Button { onRequest(facts, deal) } label: {
                Label(facts.ctaTitle(for: deal), systemImage: "signature")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .modifier(AEActionSurface(role: .primary))
                    .opacity(blocked != nil ? 0.45 : 1)
            }
            // The stable name a UI test scrolls to. It follows the selected
            // deal, so "ae-market-lease" is this row whenever Lease is
            // picked — which it is by default.
            .accessibilityIdentifier("ae-market-\(facts.name(for: deal))")
            .accessibilityLabel("\(facts.ctaTitle(for: deal)), \(facts.spec.manufacturer) \(facts.spec.model)")
            .accessibilityFocused(focus, equals: facts.spec.code)
            .disabled(blocked != nil)
            if let blocked {
                // Said the way the rest of the app says it, with the way out
                // ("…or take a loan from Finance"), not in Core's words.
                Text(Rejections.present(blocked).inline)
                    .font(.caption2)
                    .foregroundStyle(AETheme.caution)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
