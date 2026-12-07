import XCTest
import AirlineEmpireCore
@testable import AirlineEmpire

/// The lease card and its confirmation quote what signing actually takes.
///
/// Core charges only the rest of the current month at signing and starts the
/// term's full months on the 1st (`LeaseAircraftCommand.signingCharge`,
/// CORESIM-04). The shop used to say "the first due today" and subtract a
/// whole month's rate from the wallet, which was wrong for every lease not
/// signed at the very start of a month.
final class LeaseSigningCopyTests: XCTestCase {
    @MainActor
    func testMidMonthLeaseQuotesTheChargeCoreTakes() throws {
        let catalog = try ContentCatalog.loadBundled()
        let engine = SimulationEngine(state: ScenarioBootstrap.newGame(
            scenario: "founder", worldSeed: 42, startYear: 2030),
            systems: GamePipeline.standard(), catalog: catalog)
        XCTAssertEqual(engine.applyNow(FoundAirlineCommand(airlineName: "Lease Copy Air",
            kind: .player, homeAirport: "ARN", startingCash: .dollars(150_000_000))), .applied)
        let player = try XCTUnwrap(engine.state.playerAirline?.id)
        // Ten and a half days in: mid-month, and not on a tick boundary
        // that could coincide with a month's billing.
        let ticksPerDay = Int(GameCalendar.minutesPerDay / engine.state.meta.tickMinutes)
        engine.advance(ticks: ticksPerDay * 10 + ticksPerDay / 2)

        let spec = try XCTUnwrap(catalog.aircraftType("MR180"))
        let before = engine.state.ledger.balance(of: player)
        let facts = ShopDealFacts(
            spec: spec, usedAge: 8, leaseTermMonths: 60, usedPrice: spec.listPrice,
            cash: before, player: player,
            leasePenaltyMonths: catalog.tuning.fleet.earlyLeaseReturnPenaltyMonths,
            now: engine.state.clock.now, startYear: engine.state.meta.startYear)

        XCTAssertFalse(facts.leaseSigning.paysFirstMonth)
        XCTAssertLessThan(facts.price(for: .lease).cents, spec.leaseMonthly.cents)
        // The card still headlines the monthly rate, next to "per month".
        XCTAssertEqual(facts.cardPrice(for: .lease), spec.leaseMonthly)
        XCTAssertTrue(facts.consequenceText(for: .lease).contains("rest of this month"))
        XCTAssertFalse(facts.consequenceText(for: .lease).contains("first due today"))
        XCTAssertTrue(facts.dialogMessage(for: .lease)
            .contains(Format.money(facts.price(for: .lease))))

        XCTAssertEqual(engine.applyNow(facts.command(for: .lease)), .applied)
        let after = engine.state.ledger.balance(of: player)
        XCTAssertEqual(before - after, facts.price(for: .lease))
    }
}
