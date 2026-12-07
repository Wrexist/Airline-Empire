import XCTest
import AirlineEmpireCore
@testable import AirlineEmpire

/// The briefing's words for Core's states (audit DS-10).
final class VocabularyTests: XCTestCase {
    private func insolvency(_ days: Int?, fatal: Bool = false) -> String {
        Vocab.briefingAlertTitle(.insolvency(daysUntilAdministration: days, fatal: fatal))
    }

    /// Core clamps the countdown at zero (`max(0, grace - daysInsolvent)`),
    /// so zero is a real value, and "Administration in 0 days" is not a
    /// sentence a player should read on the day it happens.
    func testAdministrationOnTheLastDayIsToday() {
        XCTAssertEqual(insolvency(0), "Administration today")
        XCTAssertEqual(insolvency(0, fatal: true), "Administration today")
    }

    func testAdministrationCountdown() {
        XCTAssertEqual(insolvency(1), "Administration tomorrow")
        XCTAssertEqual(insolvency(3), "Administration in 3 days")
        XCTAssertEqual(insolvency(nil), "The airline is overdrawn")
    }

    func testCountsAgreeInNumber() {
        XCTAssertEqual(Vocab.briefingAlertTitle(.idleAircraft(count: 1)), "One aircraft is idle")
        XCTAssertEqual(Vocab.briefingAlertTitle(.idleAircraft(count: 2)), "2 aircraft are idle")
        XCTAssertEqual(Vocab.briefingAlertTitle(.groundedRoutes(count: 1)), "One route has no aircraft")
        XCTAssertEqual(Vocab.briefingAlertTitle(.losingRoutes(count: 4)), "4 routes are losing money")
    }

    /// An aircraft parked where it can never ferry to a route it could fly
    /// says where it is, not a range shortfall the route does not have.
    func testParkedOutOfReachNamesTheAirportAndDistance() {
        let text = Vocab.blocker(.parkedOutOfReach(at: "ARN", nearerEndKm: 2_100,
                                                   rangeKm: 1_450))
        XCTAssertEqual(text,
                       "Parked at ARN, \(Format.grouped(2_100)) km from the nearer end — beyond its range")
    }

    func testBeyondRangeStillSaysTheShortfall() {
        XCTAssertEqual(Vocab.blocker(.beyondRange(rangeKm: 1_600, distanceKm: 4_452)),
                       "\(Format.grouped(2_852)) km beyond its range")
    }
}
