import XCTest
import AirlineEmpireCore
@testable import AirlineEmpire

/// `Format` is on every screen and had no tests (audit DS-07).
///
/// Expectations that contain a locale-formatted number are built with
/// `Format.decimal` / `Format.grouped` themselves, so the suite holds in any
/// simulator locale; what is pinned is the unit, the sign and the rounding.
final class FormatTests: XCTestCase {
    private func money(cents: Int64) -> String { Format.money(Money(cents: cents)) }

    // MARK: Sign

    /// A loss that rounds to nothing is nothing. "−$0" in red (`MoneyText`)
    /// reads as a loss the player cannot find.
    func testASmallLossThatRoundsToZeroHasNoSign() {
        XCTAssertEqual(money(cents: -40), "$0")
        XCTAssertEqual(money(cents: -49), "$0")
        XCTAssertEqual(money(cents: 0), "$0")
        XCTAssertEqual(money(cents: 40), "$0")
    }

    func testARealLossKeepsItsSign() {
        XCTAssertEqual(money(cents: -100), "−$1")
        XCTAssertEqual(money(cents: -2_500_000_00), "−$\(Format.decimal(2.5, places: 1))M")
    }

    // MARK: Unit boundaries — chosen on the rounded figure

    /// $9,999.50 rounds to $10,000, and $10,000 is "$10k": the branch has to
    /// be chosen after rounding, or the same amount prints two ways.
    func testTheThousandsBoundaryIsChosenAfterRounding() {
        XCTAssertEqual(money(cents: 999_950), "$10k")
        XCTAssertEqual(money(cents: 1_000_000), "$10k")
        XCTAssertEqual(money(cents: 999_949), "$\(Format.grouped(9_999))")
    }

    func testWholeDollarsBelowTenThousandAreGrouped() {
        XCTAssertEqual(money(cents: 999_900), "$\(Format.grouped(9_999))")
        XCTAssertEqual(money(cents: 12_300), "$123")
    }

    func testMillionsBeginWhereThousandsWouldReachOneThousand() {
        XCTAssertEqual(Format.money(.dollars(999_499)), "$999k")
        XCTAssertEqual(Format.money(.dollars(999_500)), "$\(Format.decimal(1.0, places: 1))M")
        XCTAssertEqual(Format.money(.dollars(120_000_000)), "$\(Format.decimal(120, places: 1))M")
    }

    func testBillionsBeginWhereMillionsWouldReachOneThousand() {
        XCTAssertEqual(Format.money(.dollars(999_949_999)), "$\(Format.decimal(999.9, places: 1))M")
        XCTAssertEqual(Format.money(.dollars(999_950_000)), "$\(Format.decimal(1.0, places: 2))B")
    }

    // MARK: Time and dates

    func testDuration() {
        XCTAssertEqual(Format.duration(minutes: 0), "0 min")
        XCTAssertEqual(Format.duration(minutes: -5), "0 min")
        XCTAssertEqual(Format.duration(minutes: 40), "40 min")
        XCTAssertEqual(Format.duration(minutes: 120), "2h")
        XCTAssertEqual(Format.duration(minutes: 80), "1h 20m")
    }

    func testDaysAgreesInNumber() {
        XCTAssertEqual(Format.days(1), "1 day")
        XCTAssertEqual(Format.days(0), "0 days")
        XCTAssertEqual(Format.days(2), "2 days")
    }

    /// The spelled date is what VoiceOver reads for the time menu (DS-12);
    /// the ISO date stays the clock header's timestamp.
    func testDates() {
        // GameDate's memberwise initialiser is internal to Core; build it
        // the way the game does, from a time on the calendar.
        let midnight = GameCalendar.time(year: 2031, month: 3, day: 14, startYear: 2030)
        let date = GameCalendar.date(at: SimTime(rawMinutes: midnight.rawMinutes + 6 * 60 + 5),
                                     startYear: 2030)
        XCTAssertEqual(Format.date(date), "2031-03-14")
        XCTAssertEqual(Format.longDate(date), "14 Mar 2031")
        XCTAssertEqual(Format.shortDate(date), "14 Mar")
        XCTAssertEqual(Format.clock(date), "06:05")
        XCTAssertEqual(Format.monthAbbreviation(13), "—")
    }
}
