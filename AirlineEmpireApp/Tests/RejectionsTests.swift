import XCTest
import AirlineEmpireCore
@testable import AirlineEmpire

/// The player-facing reading of every refusal (APP-OPS-03, APP-OPS-11).
///
/// Each was a wrong sentence a player met in place of a decision: a title
/// repeated by the explanation after it, a caption that stopped mid-sentence,
/// a cash refusal with no way out.
final class RejectionsTests: XCTestCase {
    /// Every code Core's contract test knows a command can produce, plus the
    /// two cash codes from the refit and airport commands and the app's own
    /// timeout. The message is written the way Core writes them: no full stop.
    private let codes = [
        "airline.badName", "airline.nameTaken",
        "finance.insufficientFunds", "finance.overLeveraged", "finance.tooManyLoans",
        "finance.noSuchLoan",
        "fleet.alreadyAssigned", "fleet.assigned", "fleet.badLeaseTerm",
        "fleet.badUsedAge", "fleet.cannotSellLeased", "fleet.inFlight",
        "fleet.insufficientFunds", "fleet.notAssigned", "fleet.notDelivered",
        "fleet.notLeased", "fleet.notReturnableNow", "fleet.notSellableNow",
        "progression.alreadyCompleted", "progression.alreadyRunning",
        "progression.eraLocked", "progression.insufficientFunds",
        "progression.lockedCategory", "progression.tooManyPrograms",
        "route.badFrequency", "route.badPrice", "route.beyondRange",
        "route.duplicate", "route.flightsAirborne", "route.noSlots",
        "route.runwayTooSmall", "route.sameAirport", "route.tooLongForDay",
        "route.tooShort", "route.unreachableFromLocation",
        "aircraft.refitFunds", "airport.insufficientFunds", "aircraft.notOwned",
        "access.proRequired", "app.notConfirmed",
    ]

    private func occurrences(of needle: String, in text: String) -> Int {
        text.components(separatedBy: needle).count - 1
    }

    @MainActor
    func testNoReadingRepeatsItsTitleOrEndsMidSentence() {
        for code in codes {
            let refusal = Rejections.present(CommandRejection(code: code,
                                                              message: "Core says no"))
            for text in [refusal.reason, refusal.advice, refusal.summary] {
                XCTAssertEqual(occurrences(of: refusal.title, in: text), 1,
                               "\(code): \(text)")
                XCTAssertTrue(text.last.map { ".!?".contains($0) } ?? false,
                              "\(code) does not end a sentence: \(text)")
            }
        }
    }

    /// Core's own sentence for a frequency raise, which used to follow the
    /// title word for word.
    @MainActor
    func testNoSlotsDoesNotSayItTwice() {
        let refusal = Rejections.present(CommandRejection(
            code: "route.noSlots", message: "No free slots for the added frequency"))
        XCTAssertEqual(occurrences(of: "No free slots", in: refusal.reason), 1, refusal.reason)
        XCTAssertFalse(refusal.summary.contains("less congested airport"), refusal.summary)
    }

    @MainActor
    func testEveryCashRefusalSaysSoAndOffersAWayOut() {
        for code in ["fleet.insufficientFunds", "finance.insufficientFunds",
                     "progression.insufficientFunds", "aircraft.refitFunds",
                     "airport.insufficientFunds"] {
            let refusal = Rejections.present(CommandRejection(code: code, message: "No cash"))
            XCTAssertEqual(refusal.title, "Not enough cash", code)
            XCTAssertNotNil(refusal.suggestion, code)
        }
    }

    @MainActor
    func testRefitOnAnotherAirlinesAircraftIsAnInvariant() {
        XCTAssertTrue(Rejections.isInternal("aircraft.notOwned"))
        XCTAssertEqual(Rejections.present(CommandRejection(
            code: "aircraft.notOwned", message: "Choose an aircraft in your fleet")).title,
                       "Something went wrong")
    }

    /// One spelling: the app says "programmes", Core "programs".
    @MainActor
    func testProgrammeCopyIsTheAppsSpelling() {
        for code in ["progression.eraLocked", "progression.tooManyPrograms",
                     "progression.alreadyRunning"] {
            let text = Rejections.present(CommandRejection(
                code: code, message: "Capability programs open later")).summary
            XCTAssertFalse(text.contains("program "), "\(code): \(text)")
            XCTAssertFalse(text.contains("programs"), "\(code): \(text)")
        }
    }

    @MainActor
    func testTimeoutHasItsOwnReading() {
        let refusal = Rejections.present(Rejections.notConfirmed)
        XCTAssertEqual(refusal.title, "Did not go through")
        XCTAssertFalse(Rejections.isInternal(Rejections.notConfirmed.code))
    }
}
