import XCTest
import AirlineEmpireCore
@testable import AirlineEmpire

/// The formatting and copy decisions behind the management-screens audit
/// (MGMT-08, 16, 18, 19, 21). Each was a phrase that read wrong or could
/// drift from Core; pinned here where it is cheap to check.
final class ScreensMgmtFixTests: XCTestCase {

    /// "1 month", never "1.0 months"; the singular follows the rounded figure.
    func testMonthsPluralisesOnTheRoundedFigure() {
        XCTAssertEqual(Format.months(1.0), "1 month")
        XCTAssertEqual(Format.months(0.96), "1 month")
        XCTAssertEqual(Format.months(2.5), "\(Format.decimal(2.5, places: 1)) months")
        XCTAssertEqual(Format.months(0.4), "\(Format.decimal(0.4, places: 1)) months")
    }

    /// One rendering for every loan rate: the loan list, the Borrow quote and
    /// the rescue card used to disagree on "15%" vs "15.0%".
    func testRateRendersBasisPointsWithOneDecimal() {
        XCTAssertEqual(Format.rate(basisPoints: 1_500),
                       (0.15).formatted(.percent.precision(.fractionLength(1))))
        XCTAssertEqual(Format.rate(basisPoints: 725),
                       (0.0725).formatted(.percent.precision(.fractionLength(1))))
    }

    @MainActor
    func testRescueCardUsesTheSharedRate() {
        XCTAssertEqual(RescueOfferCard.rate,
                       Format.rate(basisPoints: RescueOffer.annualRateBasisPoints))
    }

    /// "8.9M people", not "8,900 thousand people".
    func testPopulationReadsInMillions() {
        XCTAssertEqual(Format.population(thousands: 8_900),
                       "\(Format.decimal(8.9, places: 1))M")
        XCTAssertEqual(Format.population(thousands: 21_300),
                       "\(Format.decimal(21.3, places: 0))M")
        XCTAssertEqual(Format.population(thousands: 450), "450k")
    }

    /// The banner's countdown matches the briefing alert for the same moment.
    func testAdministrationCountdownNamesTheLastTick() {
        XCTAssertEqual(Format.administrationCountdown(days: 0), "restructuring today")
        XCTAssertEqual(Format.administrationCountdown(days: 1), "1 day left")
        XCTAssertEqual(Format.administrationCountdown(days: 4), "4 days left")
    }

    func testCountedPluralises() {
        XCTAssertEqual(Format.counted(1, "sound is", "sounds are"), "1 sound is")
        XCTAssertEqual(Format.counted(3, "sound is", "sounds are"), "3 sounds are")
    }

    /// The reputation blend is quoted from Core's weights, not typed by hand.
    @MainActor
    func testReputationBlendSentenceQuotesCoreWeights() {
        let sentence = PassengerExperienceView.blendSentence
        let w = Reputation.weights
        XCTAssertTrue(sentence.contains("punctuality \(Format.percent(w.punctuality))"), sentence)
        XCTAssertTrue(sentence.contains("service \(Format.percent(w.service))"), sentence)
        XCTAssertTrue(sentence.contains("value \(Format.percent(w.valuePerception))"), sentence)
    }

    /// The comfort card quotes the lounge cap from Core's tuning (plan §9.7).
    @MainActor
    func testComfortDetailQuotesTheLoungeCap() {
        let cap = AirportFacilityTuning.standard.loungeComfortReputationCap
        let points = Int((cap * 100).rounded())
        let detail = PassengerExperienceView.comfortDetail(nil, loungeCap: cap)
        XCTAssertTrue(detail.contains("Lounges on your routes add up to \(points) points."), detail)
    }

    /// Administration copy no longer promises the flying fleet is safe.
    func testAdministrationCopyMentionsMoreThanIdleAircraft() {
        XCTAssertFalse(Vocab.administrationConsequence.contains("idle aircraft at"))
        XCTAssertTrue(Vocab.administrationConsequence.contains("weakest routes"))
        XCTAssertFalse(Vocab.administrationFeedLine.contains("idle aircraft were sold"))
    }
}
