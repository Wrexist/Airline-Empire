import SwiftUI
import AirlineEmpireCore

struct ContractBoard: View {
    @Environment(GameController.self) private var controller

    var body: some View {
        if let state = controller.snapshot, state.progression.hasMilestone("firstFlight") {
            let offers = ContractOffer.offers(in: state)
            AECard {
                VStack(alignment: .leading, spacing: AETheme.spacingS) {
                    Text("Optional contracts").font(.headline)
                    Text("Choose one per calendar month. Complete it by the stated deadline for a bonus. There is no deposit or penalty for missing the target.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(offers, id: \.choice) { offer in
                        let deadline = Self.lastDay(of: offer.deadline, startYear: state.meta.startYear)
                        VStack(alignment: .leading, spacing: AETheme.spacingXS) {
                            Text(title(offer.kind)).font(.subheadline.weight(.semibold))
                            Text("Completion bonus: \(Format.money(offer.reward))")
                                .font(.caption)
                            Text("Complete by the end of \(deadline)")
                                .font(.caption).foregroundStyle(.secondary)
                            ConfirmableButton(title: "Accept this contract?",
                                              message: "\(title(offer.kind)) by the end of \(deadline). Earn \(Format.money(offer.reward)). Only activity after acceptance counts. This uses this month's offer.",
                                              confirmTitle: "Accept contract", role: nil,
                                              action: { controller.submit(AcceptContractCommand(choice: offer.choice)) }) {
                                Text("Accept \(offer.choice == .flights ? "flight" : "passenger") contract")
                                    .frame(minHeight: 44)
                            }
                            .accessibilityIdentifier("ae-contract-\(offer.choice.rawValue)")
                        }
                    }
                    if offers.isEmpty {
                        Text(Self.emptyText(
                            hasActiveContract: state.progression.missions.contains { mission in
                                switch mission.kind {
                                case .flightContract, .passengerContract: true
                                case .boomRush: false
                                }
                            },
                            year: state.currentDate.year, month: state.currentDate.month))
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The last day that counts. Core's deadline is midnight at the *start*
    /// of its date (missions settle at midnight), so "Deadline: 5 Mar 2031,
    /// 00:00" invited a player to keep flying through 5 March, which does
    /// not count (APP-OPS-13). The day before the deadline, said as "the end
    /// of", is the same instant in words.
    static func lastDay(of deadline: SimTime, startYear: Int) -> String {
        let last = SimTime(rawMinutes: max(0, deadline.rawMinutes - 1))
        return Format.longDate(GameCalendar.date(at: last, startYear: startYear))
    }

    /// Why there is nothing to accept. "Finish the active contract" was
    /// shown with none active — after this month's was completed or failed —
    /// when the only wait is for the calendar (APP-OPS-12). Mirrors the
    /// conditions in `ContractOffer.offers(in:)`.
    static func emptyText(hasActiveContract: Bool, year: Int, month: Int) -> String {
        if hasActiveContract {
            return "Finish your active contract first. A new offer follows in the next calendar month."
        }
        let nextMonth = month == 12 ? 1 : month + 1
        let nextYear = month == 12 ? year + 1 : year
        return "This month's contract is taken. Next offers arrive on 1 \(Format.monthAbbreviation(nextMonth)) \(nextYear)."
    }

    private func title(_ kind: MissionKind) -> String {
        switch kind {
        case .flightContract(let target): "Complete \(Format.count(target)) flights"
        case .passengerContract(let target): "Carry \(Format.count(target)) passengers"
        case .boomRush: "Tourism opportunity"
        }
    }
}
