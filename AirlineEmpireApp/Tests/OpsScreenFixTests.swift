import XCTest
import AirlineEmpireCore
@testable import AirlineEmpire

/// The pure decisions behind the operations-screen audit fixes
/// (APP-OPS-01..30). Each was a wrong answer a screen gave with a straight
/// face, pinned here where it is cheap to check.
final class OpsScreenFixTests: XCTestCase {

    // MARK: Search (APP-OPS-09)

    @MainActor
    func testSearchIgnoresSurroundingSpaceCaseAndDiacritics() {
        XCTAssertEqual(SearchMatch.needle("zurich "), "zurich")
        XCTAssertTrue(SearchMatch.matches(SearchMatch.needle("zurich "), in: ["ZRH", "Zürich"]))
        XCTAssertTrue(SearchMatch.matches("Sao", in: ["GRU", "São Paulo"]))
        XCTAssertTrue(SearchMatch.matches("lhr", in: ["LHR", "London"]))
        XCTAssertFalse(SearchMatch.matches("Paris", in: ["LHR", "London"]))
        // Nothing typed, or only a space, hides nothing.
        XCTAssertTrue(SearchMatch.matches(SearchMatch.needle("  "), in: ["LHR"]))
    }

    // MARK: Route board ordering (APP-OPS-15)

    @MainActor
    func testUnflownRouteIsNotRankedAsAThinOne() {
        let healthy = RoutesList.attentionRank(assignedAircraft: 1, isLosing: false,
                                               hasFlown: true, loadFactor: 0.8)
        let unflown = RoutesList.attentionRank(assignedAircraft: 1, isLosing: false,
                                               hasFlown: false, loadFactor: 0)
        let thin = RoutesList.attentionRank(assignedAircraft: 1, isLosing: false,
                                            hasFlown: true, loadFactor: 0.3)
        let grounded = RoutesList.attentionRank(assignedAircraft: 0, isLosing: false,
                                                hasFlown: false, loadFactor: 0)
        XCTAssertEqual(unflown, healthy)
        XCTAssertLessThan(thin, unflown)
        XCTAssertLessThan(grounded, thin)
    }

    @MainActor
    func testUnflownRoutesSortLastByLoad() {
        XCTAssertLessThan(RoutesList.loadSortKey(hasFlown: false, loadFactor: 0),
                          RoutesList.loadSortKey(hasFlown: true, loadFactor: 0))
        XCTAssertLessThan(RoutesList.loadSortKey(hasFlown: true, loadFactor: 0.5),
                          RoutesList.loadSortKey(hasFlown: true, loadFactor: 0.8))
    }

    // MARK: Copy (APP-OPS-01, -12, -25)

    @MainActor
    func testBookingNoteSaysWhatIsTrueInAContestedMarket() {
        XCTAssertTrue(RouteDetailView.bookingNote(left: 0).contains("every passenger who chose you"))
        XCTAssertFalse(RouteDetailView.bookingNote(left: 0).contains("everyone this market offers"))
        XCTAssertTrue(RouteDetailView.bookingNote(left: 1).hasPrefix("1 is still looking"))
        XCTAssertTrue(RouteDetailView.bookingNote(left: 12).hasPrefix("12 are still looking"))
    }

    @MainActor
    func testAgeUnderAYearIsNotZero() {
        XCTAssertEqual(FleetRow.ageText(0.3), "<1y")
        XCTAssertEqual(FleetRow.ageText(0.9, unit: " y"), "<1 y")
        XCTAssertEqual(FleetRow.ageText(5.2), "5y")
    }

    @MainActor
    func testExactMoneyPutsTheSignBeforeTheDollar() {
        let negative = Format.moneyExact(Money(cents: -1_200))
        XCTAssertTrue(negative.hasPrefix("−$"), negative)
        XCTAssertFalse(negative.contains("$-"), negative)
        XCTAssertTrue(Format.moneyExact(Money(cents: 1_250)).hasPrefix("$"))
    }

    // MARK: World-event timing (APP-OPS-04)

    private func time(day: Int64, hour: Int64) -> SimTime {
        SimTime(rawMinutes: day * GameCalendar.minutesPerDay + hour * 60)
    }

    @MainActor
    func testEventTimingCountsCalendarDays() {
        let now = time(day: 10, hour: 20)
        // Ten hours away, but tomorrow.
        XCTAssertEqual(WorldEventsView.timingText(hasStarted: false,
                                                  beginsAt: time(day: 11, hour: 6),
                                                  endsAt: time(day: 14, hour: 0),
                                                  now: now, startYear: 2030),
                       "Starts tomorrow")
        XCTAssertEqual(WorldEventsView.timingText(hasStarted: false,
                                                  beginsAt: time(day: 10, hour: 23),
                                                  endsAt: time(day: 14, hour: 0),
                                                  now: now, startYear: 2030),
                       "Starts today")
        // Six hours left, but it ends tomorrow, not today.
        let earlyTomorrow = WorldEventsView.timingText(hasStarted: true,
                                                       beginsAt: time(day: 8, hour: 0),
                                                       endsAt: time(day: 11, hour: 2),
                                                       now: now, startYear: 2030)
        XCTAssertTrue(earlyTomorrow.hasSuffix("ends tomorrow"), earlyTomorrow)
        // 47 hours: two calendar days out, as the printed date says.
        let fortySeven = WorldEventsView.timingText(hasStarted: true,
                                                    beginsAt: time(day: 8, hour: 0),
                                                    endsAt: time(day: 12, hour: 19),
                                                    now: now, startYear: 2030)
        XCTAssertTrue(fortySeven.hasSuffix("2 days left"), fortySeven)
    }

    // MARK: Contracts (APP-OPS-12, -13)

    @MainActor
    func testContractDeadlineNamesTheLastDayThatCounts() {
        let deadline = SimTime(rawMinutes: 30 * GameCalendar.minutesPerDay)
        let lastDay = Format.longDate(GameCalendar.date(
            at: SimTime(rawMinutes: 29 * GameCalendar.minutesPerDay), startYear: 2030))
        XCTAssertEqual(ContractBoard.lastDay(of: deadline, startYear: 2030), lastDay)
    }

    @MainActor
    func testEmptyContractBoardSaysWhyItIsEmpty() {
        XCTAssertTrue(ContractBoard.emptyText(hasActiveContract: true, year: 2031, month: 3)
            .contains("active contract"))
        let waiting = ContractBoard.emptyText(hasActiveContract: false, year: 2031, month: 12)
        XCTAssertFalse(waiting.contains("active contract"), waiting)
        XCTAssertTrue(waiting.contains("1 Jan 2032"), waiting)
    }
}
