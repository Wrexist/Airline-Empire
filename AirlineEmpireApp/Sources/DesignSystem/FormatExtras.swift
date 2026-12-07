import Foundation

/// Formatting helpers added alongside the ones in `Theme.swift`, kept in
/// their own file so the shared `Format` table is not edited by every fix
/// that needs one more phrase. Same rules as there: locale-aware numbers, and
/// a singular wherever "1 months" would otherwise slip through.
extension Format {
    /// A forecast count of months to one decimal: "2.5 months", "1 month".
    /// The singular is chosen from the *rounded* figure, so 0.96 reads
    /// "1 month" rather than "1.0 months" (MGMT-08).
    static func months(_ value: Double) -> String {
        let rounded = (value * 10).rounded() / 10
        if rounded == 1 { return "1 month" }
        return "\(decimal(value, places: 1)) months"
    }

    /// An annual interest rate held in basis points, as "15.0%". One
    /// rendering for the loan list, the borrow quote and the rescue offer,
    /// which had three (MGMT-16). One decimal because the offered rate moves
    /// in steps smaller than a whole percent.
    static func rate(basisPoints: Int) -> String {
        (Double(basisPoints) / 10_000).formatted(.percent.precision(.fractionLength(1)))
    }

    /// A catchment population, stored in thousands, as "8.9M" or "450k".
    /// Above ten million the decimal is noise and is dropped. Used where the
    /// airport screens printed "8,900 thousand people" (MGMT-21).
    static func population(thousands: Int) -> String {
        guard thousands >= 1_000 else {
            return "\(grouped(Int64(max(0, thousands))))k"
        }
        let millions = Double(thousands) / 1_000
        return millions >= 10
            ? "\(decimal(millions, places: 0))M"
            : "\(decimal(millions, places: 1))M"
    }

    /// Time left before administration, as the banner says it. `0` is "due
    /// at the very next daily tick" (`SolvencyModel.daysUntilAdministration`)
    /// and read "0 days left" while the briefing alert said something else
    /// for the same moment (MGMT-08); it matches `Vocab.briefingAlertTitle`.
    static func administrationCountdown(days: Int) -> String {
        days <= 0 ? "restructuring today" : "\(Format.days(days)) left"
    }

    /// A count with its noun, singular or plural: "1 sound", "3 sounds".
    static func counted(_ count: Int, _ singular: String, _ plural: String) -> String {
        "\(grouped(Int64(count))) \(count == 1 ? singular : plural)"
    }
}
