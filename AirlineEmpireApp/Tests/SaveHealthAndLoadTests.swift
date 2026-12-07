import XCTest
import AirlineEmpireCore
@testable import AirlineEmpire

/// Saving and opening, from the player's side (core-persistence audit
/// CORE-01/02/04/08/10/12, SHELL-04, MGMT-23/24): what the menu says when a
/// save will not open, that opening one no longer blocks the main actor,
/// and that a game which has stopped saving says so.
final class SaveHealthAndLoadTests: XCTestCase {
    private var root: URL!

    override func setUp() {
        super.setUp()
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
        super.tearDown()
    }

    @MainActor
    private func waitUntil(_ what: String, seconds: Double = 10,
                           _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("Timed out waiting for \(what)")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    /// Writes `bytes` as every rolled generation of a slot.
    private func writeSlot(_ slot: String, bytes: Data) throws {
        let directory = root.appendingPathComponent("slot-\(slot)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for name in [FileSaveStore.currentName] + FileSaveStore.backupNames {
            try bytes.write(to: directory.appendingPathComponent(name))
        }
    }

    // MARK: Opening a slot (CORE-04, SHELL-04, CORE-02)

    @MainActor
    func testADamagedSlotSaysItIsDamaged() async throws {
        try writeSlot("broken", bytes: Data("not a save at all".utf8))
        let controller = GameController(savesDirectory: root)
        controller.loadGame(slot: "broken")
        try await waitUntil("the failure") { !controller.isLoading && controller.startupFailure != nil }
        let message = try XCTUnwrap(controller.startupFailure)
        XCTAssertTrue(message.contains("damaged"), message)
        XCTAssertFalse(message.contains("DecodingError"), message)
        XCTAssertFalse(message.contains("newer version"), "Damage is not a version problem: \(message)")
        XCTAssertFalse(controller.hasGame)
    }

    @MainActor
    func testASaveFromTheFutureSaysUnsupportedFormat() async throws {
        let state = ScenarioBootstrap.newGame(scenario: "founder", worldSeed: 4, startYear: 2030)
        let valid = String(decoding: try JSONSaveCodec().encode(state), as: UTF8.self)
        let future = valid.replacingOccurrences(of: "\"formatVersion\":\(SaveFormat.currentVersion)",
                                                with: "\"formatVersion\":99")
        try writeSlot("future", bytes: Data(future.utf8))
        let controller = GameController(savesDirectory: root)
        controller.loadGame(slot: "future")
        try await waitUntil("the failure") { !controller.isLoading && controller.startupFailure != nil }
        XCTAssertTrue(try XCTUnwrap(controller.startupFailure).contains("unsupported format"))
    }

    /// The decode runs off the main actor: `loadGame` returns at once with
    /// the menu's progress up, and the game arrives after.
    @MainActor
    func testOpeningASlotShowsProgressAndThenTheGame() async throws {
        let controller = GameController(savesDirectory: root)
        controller.startNewGame(airlineName: "Resumed", home: "ARN", seed: 5, scenario: "founder")
        try await waitUntil("the new game") { controller.snapshot?.playerAirline != nil }
        let slot = try XCTUnwrap(controller.activeSaveSlot)
        let saved = await controller.saveAndQuit()
        XCTAssertTrue(saved)

        controller.loadGame(slot: slot)
        XCTAssertTrue(controller.isLoading, "Opening must not finish synchronously on the main actor")
        XCTAssertFalse(controller.hasGame)
        controller.loadGame(slot: slot) // A second tap while loading is ignored.
        try await waitUntil("the loaded game") { controller.snapshot?.playerAirline != nil }
        XCTAssertFalse(controller.isLoading)
        XCTAssertEqual(controller.snapshot?.playerAirline?.name, "Resumed")
        controller.setPumping(false)
    }

    // MARK: A game that stopped saving (CORE-01, CORE-08)

    @MainActor
    func testFailingAutosaveRaisesTheWarningAndClearsOnSuccess() async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let saves = root.appendingPathComponent("saves")
        try Data("occupied by a file".utf8).write(to: saves)
        let controller = GameController(savesDirectory: saves)
        controller.startNewGame(airlineName: "Unsaved", home: "ARN", seed: 6, scenario: "founder")
        try await waitUntil("the new game") { controller.snapshot?.playerAirline != nil }
        controller.setPumping(false)
        // The founding save failed; one failure is not yet a pattern.
        XCTAssertNotNil(controller.quietSaveFailure)
        XCTAssertNil(controller.saveHealthWarning)

        // A game day: the autosave fails too.
        controller.advanceToNextMorning()
        try await waitUntil("the warning") { controller.saveHealthWarning != nil }
        XCTAssertGreaterThanOrEqual(controller.saveHealth.consecutiveFailures, 2)
        XCTAssertEqual(controller.saveHealth.lastAttempt, .autosave)
        let quiet = try XCTUnwrap(controller.quietSaveFailure)
        XCTAssertTrue(quiet.contains("did not complete"), quiet)
        XCTAssertTrue(controller.saveHealthWarning?.retryCanHelp == true)

        controller.dismissSaveHealthWarning()
        XCTAssertNil(controller.saveHealthWarning, "Hide hides it")

        // Storage back: the next save clears everything.
        try FileManager.default.removeItem(at: saves)
        controller.saveNow()
        try await waitUntil("recovery") { !controller.saveHealth.isFailing }
        XCTAssertNil(controller.quietSaveFailure)
        XCTAssertNil(controller.saveHealthWarning)

        controller.quitToMenu()
        XCTAssertEqual(controller.saveHealth, .healthy)
    }

    func testIntegrityAdviceNeverBlamesStorage() {
        let text = GameController.quietFailureText(SaveFailure(SaveError.failedIntegrityCheck))
        XCTAssertFalse(text.contains("storage"), text)
        let full = GameController.quietFailureText(SaveFailure(POSIXError(.ENOSPC)))
        XCTAssertTrue(full.contains("storage"), full)
    }

    // MARK: The menu's list (CORE-10, CORE-12)

    @MainActor
    func testSlotsAreListedNewestFirst() throws {
        let manager = SaveManager(store: FileSaveStore(rootDirectory: root))
        let state = ScenarioBootstrap.newGame(scenario: "founder", worldSeed: 7, startYear: 2030)
        try manager.save(state, slot: "aaa-older", at: Date(timeIntervalSince1970: 1_000))
        try manager.save(state, slot: "zzz-newer", at: Date(timeIntervalSince1970: 2_000))
        let controller = GameController(savesDirectory: root)
        XCTAssertEqual(controller.availableSlots().map(\.slot), ["zzz-newer", "aaa-older"])

        let meta = SlotMeta(airlineName: "A", gameDateDescription: "2031-04-07",
                            netWorthCents: 0, savedAtTick: 0, era: "regional",
                            savedAt: Date(timeIntervalSince1970: 5))
        let ordered = GameController.newestFirst([("b", nil), ("a", meta), ("c", nil)])
        XCTAssertEqual(ordered.map(\.slot), ["a", "b", "c"], "A slot without a date goes last")
        XCTAssertEqual(NewGameView.menuDate(meta), "7 Apr 2031")
    }

    /// "Start a new airline" from the game-over screen right after a
    /// background save began must not bring the collapsed airline back.
    @MainActor
    func testStartAgainDoesNotResurrectTheDeletedSlot() async throws {
        let controller = GameController(savesDirectory: root)
        controller.startNewGame(airlineName: "Collapsed", home: "ARN", seed: 8, scenario: "founder")
        try await waitUntil("the new game") { controller.snapshot?.playerAirline != nil }
        controller.setPumping(false)
        let slot = try XCTUnwrap(controller.activeSaveSlot)
        controller.saveOnBackground()
        controller.startAgain(fromCollapsed: 8)
        XCTAssertFalse(controller.availableSlots().contains { $0.slot == slot })
        try await Task.sleep(for: .milliseconds(1_500))
        XCTAssertFalse(controller.availableSlots().contains { $0.slot == slot },
                       "A late background save recreated the deleted slot")
    }

    // MARK: Founding screen inputs (MGMT-23, MGMT-24)

    func testAirportSearchIgnoresAccentsAndCase() throws {
        let catalog = try ContentCatalog.loadBundled()
        XCTAssertTrue(HomeAirportPicker.filter("Sao Paulo", catalog: catalog).contains("GRU"))
        XCTAssertTrue(HomeAirportPicker.filter("malaga", catalog: catalog).contains("AGP"))
        XCTAssertTrue(HomeAirportPicker.filter("arn", catalog: catalog).contains("ARN"))
        XCTAssertEqual(HomeAirportPicker.filter("", catalog: catalog), catalog.orderedAirportCodes)
    }

    func testSeedFieldKeepsOnlyAParseableNumber() {
        XCTAssertEqual(NewGameView.cleanedSeed("12 345"), "12345")
        XCTAssertEqual(NewGameView.cleanedSeed("abc"), "")
        let long = NewGameView.cleanedSeed(String(repeating: "9", count: 30))
        XCTAssertEqual(long.count, 19)
        XCTAssertNotNil(UInt64(long))
    }
}
