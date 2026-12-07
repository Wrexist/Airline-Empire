import Foundation
import Testing
@testable import AirlineEmpireCore

@Suite("Save store & manager")
struct SaveStoreTests {
    /// Per-test scratch directory (parallel-safe).
    static func scratch() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ae-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func populatedState() throws -> (GameState, ContentCatalog) {
        let (engine, _, _) = try DemandFixtures.market(fare: Money.dollars(129))
        engine.advance(ticks: Fixtures.ticksPerDay * 20)
        return (engine.state, engine.catalog)
    }

    /// A manager checking saves against the fixture's own content. The
    /// default manager checks against the shipped catalog, which has no
    /// Metroburg or Costport, and would rightly refuse these saves.
    static func manager(_ root: URL, _ catalog: ContentCatalog) -> SaveManager {
        SaveManager(store: FileSaveStore(rootDirectory: root),
                    codec: JSONSaveCodec(catalog: catalog))
    }

    @Test func saveLoadRoundTripOnDisk() throws {
        let root = Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (state, catalog) = try Self.populatedState()
        let manager = Self.manager(root, catalog)

        try manager.save(state, slot: "1")
        let loaded = try manager.load(slot: "1")
        #expect(loaded.generation == 0)
        #expect(loaded.state == state)
        // Meta was written and is sane.
        let meta = try #require(manager.store.meta(slot: "1"))
        #expect(meta.airlineName == "Anchor Air")
        #expect(meta.savedAtTick == state.clock.tickCount)
        #expect(manager.store.slots() == ["1"])
    }

    @Test func rotationKeepsTwoBackups() throws {
        let root = Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        var (state, catalog) = try Self.populatedState()
        let manager = Self.manager(root, catalog)

        try manager.save(state, slot: "1") // gen A
        let engine = SimulationEngine(state: state, systems: GamePipeline.standard(),
                                      catalog: catalog)
        engine.advance(ticks: Fixtures.ticksPerDay * 3)
        state = engine.state
        try manager.save(state, slot: "1") // gen B
        engine.advance(ticks: Fixtures.ticksPerDay * 3)
        try manager.save(engine.state, slot: "1") // gen C

        let files = manager.store.candidates(slot: "1")
        // Current, two rolled backups, and the daily point (all three saves
        // fell within one real day, so it still holds the first).
        #expect(files.count == 4)
        // Newest is current; backups hold the two prior generations.
        let current = try manager.load(slot: "1")
        #expect(current.state == engine.state)
    }

    @Test func corruptedCurrentFallsBackToBackup() throws {
        let root = Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (stateA, catalog) = try Self.populatedState()
        let manager = Self.manager(root, catalog)
        try manager.save(stateA, slot: "1")
        let engine = SimulationEngine(state: stateA, systems: GamePipeline.standard(),
                                      catalog: catalog)
        engine.advance(ticks: Fixtures.ticksPerDay * 2)
        try manager.save(engine.state, slot: "1")

        // Corrupt the current file (simulated disk damage after valid write).
        let current = manager.store.slotDirectory("1")
            .appendingPathComponent(FileSaveStore.currentName)
        var bytes = try Data(contentsOf: current)
        bytes[bytes.count / 2] ^= 0xFF
        try bytes.write(to: current)

        let loaded = try manager.load(slot: "1")
        #expect(loaded.generation == 1)
        #expect(loaded.state == stateA)

        // The recovery moved the good generation up and set the broken one
        // aside (CORE-03).
        #expect(manager.store.quarantined(slot: "1").count == 1)

        // Corrupt everything left: nothing loads -> honest failure.
        for (_, url) in manager.store.candidates(slot: "1") {
            try Data("garbage".utf8).write(to: url)
        }
        #expect(throws: (any Error).self) {
            _ = try manager.load(slot: "1")
        }
    }

    @Test func strayTmpFileDoesNotBreakSaves() throws {
        let root = Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (state, catalog) = try Self.populatedState()
        let manager = Self.manager(root, catalog)
        // Simulate a crash mid-write: stale tmp garbage in the slot dir.
        let directory = manager.store.slotDirectory("1")
        try FileManager.default.createDirectory(at: directory,
                                                withIntermediateDirectories: true)
        try Data("half-written".utf8)
            .write(to: directory.appendingPathComponent("current.aesave.tmp"))

        try manager.save(state, slot: "1")
        let loaded = try manager.load(slot: "1")
        #expect(loaded.generation == 0)
        #expect(loaded.state == state)
    }

    /// Saving used to skip the integrity check loading enforces, and the
    /// engine's own check is an `assert` that Release strips: a broken
    /// invariant was written as the current save and rotated the good
    /// generations out behind it.
    @Test func stateThatWouldNotLoadIsNeverSaved() throws {
        let root = Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (good, catalog) = try Self.populatedState()
        let manager = Self.manager(root, catalog)
        try manager.save(good, slot: "1")

        // An aircraft owned by an airline that does not exist.
        let aircraft = try #require(good.orderedAircraftIDs.first)
        var surgery = good
        surgery.aircraft[aircraft]?.owner = AirlineID(raw: 999_999)
        let broken = surgery
        #expect(!broken.integrityViolations().isEmpty)
        #expect(throws: SaveError.self) {
            try manager.save(broken, slot: "1")
        }

        // Nothing was rotated: the good save is still the current one (and
        // the daily point the first save made).
        #expect(manager.store.candidates(slot: "1").map(\.generation) == [0, 3])
        let loaded = try manager.load(slot: "1")
        #expect(loaded.generation == 0)
        #expect(loaded.state == good)
    }

    /// A content update that renames a code must not crash old saves on
    /// their first tick (twenty-odd simulation paths force-unwrap catalog
    /// lookups). The save is refused at load with the codes it is missing.
    /// The fixture world flies Metroburg–Costport, which the shipped content
    /// does not have — exactly how a renamed airport looks to a new build.
    @Test func saveNamingContentTheGameNoLongerHasIsRefusedNotCrashed() throws {
        let root = Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (state, catalog) = try Self.populatedState()
        try Self.manager(root, catalog).save(state, slot: "1")

        let shipped = SaveManager(store: FileSaveStore(rootDirectory: root))
        #expect(throws: SaveError.missingContent(["airport COS", "airport MET"])) {
            _ = try shipped.load(slot: "1")
        }
        // The same refusal on the import/fixture path, which decodes bytes.
        let file = shipped.store.slotDirectory("1").appendingPathComponent(FileSaveStore.currentName)
        #expect(throws: SaveError.missingContent(["airport COS", "airport MET"])) {
            _ = try shipped.codec.decode(try Data(contentsOf: file))
        }
        // And it is never written over saves that would load.
        #expect(throws: SaveError.missingContent(["airport COS", "airport MET"])) {
            try shipped.save(state, slot: "2")
        }
        #expect(shipped.store.candidates(slot: "2").isEmpty)
    }

    @Test func renamedAircraftTypeIsReported() throws {
        let (state, catalog) = try Self.populatedState()
        #expect(state.unknownContentCodes(in: catalog).isEmpty)
        let renamed = try ContentCatalog(
            version: "renamed",
            airports: catalog.orderedAirportCodes.compactMap { catalog.airports[$0] },
            seasonality: Array(catalog.seasonality.values),
            aircraftTypes: [], tuning: catalog.tuning)
        #expect(state.unknownContentCodes(in: renamed) == ["aircraft type MR180"])
    }

    /// The envelope carried "0" for every save ever written. It now records
    /// the content the save was written against.
    @Test func savesRecordTheirContentVersion() throws {
        let root = Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let shippedVersion = try #require(ContentCatalog.shipped).version
        #expect(shippedVersion != "0")

        let manager = SaveManager(store: FileSaveStore(rootDirectory: root))
        try manager.save(Fixtures.newState(), slot: "v")
        let file = manager.store.slotDirectory("v").appendingPathComponent(FileSaveStore.currentName)
        let envelope = try JSONDecoder().decode(SaveEnvelope.self, from: Data(contentsOf: file))
        #expect(envelope.contentVersion == shippedVersion)

        let (state, catalog) = try Self.populatedState()
        let data = try JSONSaveCodec(catalog: catalog).encode(state)
        #expect(try JSONDecoder().decode(SaveEnvelope.self, from: data).contentVersion == "anchor")
        // No catalog, no claim.
        let bare = try JSONSaveCodec().encode(state)
        #expect(try JSONDecoder().decode(SaveEnvelope.self, from: bare).contentVersion == "0")
    }

    /// Three saves (A, B, C), then `current` breaks. The load falls back to
    /// B — and the next save must not rotate the broken C into `backup-1`
    /// (CORE-03): both backups decode, and C is kept aside, not deleted.
    @Test func recoveryNeverRotatesABrokenGenerationIntoTheBackups() throws {
        let root = Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (stateA, catalog) = try Self.populatedState()
        let manager = Self.manager(root, catalog)
        let engine = SimulationEngine(state: stateA, systems: GamePipeline.standard(),
                                      catalog: catalog)
        try manager.save(stateA, slot: "1")
        engine.advance(ticks: Fixtures.ticksPerDay)
        let stateB = engine.state
        try manager.save(stateB, slot: "1")
        engine.advance(ticks: Fixtures.ticksPerDay)
        try manager.save(engine.state, slot: "1")

        let directory = manager.store.slotDirectory("1")
        let current = directory.appendingPathComponent(FileSaveStore.currentName)
        try Data("garbage".utf8).write(to: current)

        let loaded = try manager.load(slot: "1")
        #expect(loaded.generation == 1)
        #expect(loaded.state == stateB)
        let quarantined = manager.store.quarantined(slot: "1")
        #expect(quarantined.count == 1)
        let setAside = try #require(quarantined.first)
        #expect(try Data(contentsOf: setAside) == Data("garbage".utf8))
        // The meta no longer describes the broken generation, and vouches for
        // no absence: catch-up must not credit time from a save that is gone.
        let meta = try #require(manager.store.meta(slot: "1"))
        #expect(meta.savedAtTick == stateB.clock.tickCount)
        #expect(meta.savedAt == nil)

        engine.advance(ticks: Fixtures.ticksPerDay)
        try manager.save(engine.state, slot: "1")
        for name in FileSaveStore.backupNames {
            let data = try Data(contentsOf: directory.appendingPathComponent(name))
            #expect(throws: Never.self) { _ = try manager.codec.decode(data) }
        }
        let backup1 = try manager.codec.decode(
            Data(contentsOf: directory.appendingPathComponent(FileSaveStore.backupNames[0])))
        #expect(backup1 == stateB)
        let backup2 = try manager.codec.decode(
            Data(contentsOf: directory.appendingPathComponent(FileSaveStore.backupNames[1])))
        #expect(backup2 == stateA)
        #expect(manager.store.quarantined(slot: "1").count == 1)
    }

    /// Only the newest few quarantined files are kept.
    @Test func quarantineIsBounded() throws {
        let root = Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (state, catalog) = try Self.populatedState()
        let manager = Self.manager(root, catalog)
        try manager.save(state, slot: "1")
        let current = manager.store.slotDirectory("1")
            .appendingPathComponent(FileSaveStore.currentName)
        for round in 0..<5 {
            try manager.save(state, slot: "1", at: Date(timeIntervalSince1970: Double(round)))
            try Data("garbage \(round)".utf8).write(to: current)
            _ = try manager.load(slot: "1")
        }
        #expect(manager.store.quarantined(slot: "1").count == FileSaveStore.quarantineLimit)
    }

    /// When every rolled generation is broken, the daily point opens and
    /// becomes the current generation again.
    @Test func dailyPointRestoresWhenEveryRolledGenerationIsBroken() throws {
        let root = Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (state, catalog) = try Self.populatedState()
        let manager = Self.manager(root, catalog)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try manager.save(state, slot: "1", at: start)
        let engine = SimulationEngine(state: state, systems: GamePipeline.standard(),
                                      catalog: catalog)
        for minute in 1...3 {
            engine.advance(ticks: Fixtures.ticksPerDay)
            try manager.save(engine.state, slot: "1", at: start + Double(minute * 60))
        }
        let directory = manager.store.slotDirectory("1")
        for name in [FileSaveStore.currentName] + FileSaveStore.backupNames {
            try Data("garbage".utf8).write(to: directory.appendingPathComponent(name))
        }
        let loaded = try manager.load(slot: "1")
        #expect(loaded.generation == 3)
        #expect(loaded.state == state)
        #expect(manager.store.candidates(slot: "1").map(\.generation) == [0, 3])
        #expect(try manager.load(slot: "1").generation == 0)
    }

    /// The daily point refreshes at most once per real day, whatever the
    /// game speed (CORE-15).
    @Test func dailyPointRefreshesOncePerRealDay() throws {
        let root = Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (state, catalog) = try Self.populatedState()
        let manager = Self.manager(root, catalog)
        let engine = SimulationEngine(state: state, systems: GamePipeline.standard(),
                                      catalog: catalog)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let daily = manager.store.slotDirectory("1").appendingPathComponent(FileSaveStore.dailyName)
        try manager.save(state, slot: "1", at: start)
        for index in 1...10 {
            engine.advance(ticks: Fixtures.ticksPerDay / 4)
            try manager.save(engine.state, slot: "1", at: start + Double(index) * 3_600)
        }
        #expect(try manager.codec.decode(Data(contentsOf: daily)) == state)
        try manager.save(engine.state, slot: "1", at: start + FileSaveStore.dailyInterval + 1)
        #expect(try manager.codec.decode(Data(contentsOf: daily)) == engine.state)
    }

    /// A save from a newer content build is refused outright — never
    /// skipped past to an older backup that would then overwrite it
    /// (CORE-05).
    @Test func missingContentNeverFallsBackToAnOlderGeneration() throws {
        let root = Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (state, catalog) = try Self.populatedState()
        let reduced = try ContentCatalog(
            version: "older",
            airports: catalog.orderedAirportCodes.compactMap { catalog.airports[$0] },
            seasonality: Array(catalog.seasonality.values),
            aircraftTypes: [], tuning: catalog.tuning)
        // An older generation the reduced build can open: no aircraft yet.
        var early = state
        early.aircraft = [:]
        early.flights = [:]
        for id in early.routes.keys { early.routes[id]?.assignedAircraft = [] }
        try Self.manager(root, reduced).save(early, slot: "1")
        try Self.manager(root, catalog).save(state, slot: "1")

        let older = Self.manager(root, reduced)
        #expect(throws: SaveError.missingContent(["aircraft type MR180"])) {
            _ = try older.load(slot: "1")
        }
        #expect(older.store.quarantined(slot: "1").isEmpty)
        #expect(try Self.manager(root, catalog).load(slot: "1").state == state)
    }

    @Test func metaIsWrittenAtomicallyAndAMissingMetaStillLoads() throws {
        let root = Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (state, catalog) = try Self.populatedState()
        let manager = Self.manager(root, catalog)
        try manager.save(state, slot: "1")
        try manager.save(state, slot: "1")
        let directory = manager.store.slotDirectory("1")
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: directory.path))
        #expect(names == [FileSaveStore.currentName, FileSaveStore.backupNames[0],
                          FileSaveStore.dailyName, FileSaveStore.metaName])

        let meta = directory.appendingPathComponent(FileSaveStore.metaName)
        let bytes = try Data(contentsOf: meta)
        try bytes.prefix(bytes.count / 2).write(to: meta)
        #expect(manager.store.meta(slot: "1") == nil)
        #expect(manager.store.slots() == ["1"])
        #expect(try manager.load(slot: "1").generation == 0)
    }

    /// A skipped (unchanged) save still moves the catch-up anchor, without
    /// writing or rotating anything (SHELL-06 / CORE-07).
    @Test func touchMetaMovesTheAnchorWithoutRotating() throws {
        let root = Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (state, catalog) = try Self.populatedState()
        let manager = Self.manager(root, catalog)
        let saved = Date(timeIntervalSince1970: 1_800_000_000)
        try manager.save(state, slot: "1", at: saved)
        let before = manager.store.candidates(slot: "1").map(\.generation)

        try manager.store.touchMeta(slot: "1", savedAt: saved + 7_200)
        #expect(manager.store.meta(slot: "1")?.savedAt == saved + 7_200)
        #expect(manager.store.meta(slot: "1")?.savedAtTick == state.clock.tickCount)
        #expect(manager.store.candidates(slot: "1").map(\.generation) == before)
        // Never backwards.
        try manager.store.touchMeta(slot: "1", savedAt: saved)
        #expect(manager.store.meta(slot: "1")?.savedAt == saved + 7_200)
        // Nothing to amend, nothing written.
        try manager.store.touchMeta(slot: "none", savedAt: saved)
        #expect(manager.store.slots() == ["1"])
    }

    @Test func slotMetaParsesItsGameDay() {
        let meta = SlotMeta(airlineName: "A", gameDateDescription: "2031-04-07",
                            netWorthCents: 0, savedAtTick: 0, era: "regional")
        #expect(meta.gameDay?.year == 2031)
        #expect(meta.gameDay?.month == 4)
        #expect(meta.gameDay?.day == 7)
        let odd = SlotMeta(airlineName: "A", gameDateDescription: "soon",
                           netWorthCents: 0, savedAtTick: 0, era: "regional")
        #expect(odd.gameDay == nil)
    }

    @Test func validateRefusesWhatTheLoaderWouldRefuse() throws {
        let root = Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let (good, catalog) = try Self.populatedState()
        let manager = Self.manager(root, catalog)
        try manager.validate(good)
        var broken = good
        let aircraft = try #require(good.orderedAircraftIDs.first)
        broken.aircraft[aircraft]?.owner = AirlineID(raw: 999_999)
        #expect(throws: SaveError.failedIntegrityCheck) { try manager.validate(broken) }
    }

    @Test func repeatedSaveLoadCyclesOnDiskStayIdentical() throws {
        let root = Self.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let manager = SaveManager(store: FileSaveStore(rootDirectory: root))
        let catalog = try ContentCatalog.loadBundled()
        var engine = SimulationEngine(state: Fixtures.newState(seed: 12),
                                      systems: GamePipeline.standard(), catalog: catalog)
        _ = engine.applyNow(FoundAirlineCommand(airlineName: "Cycler", kind: .player,
                                                homeAirport: "ARN",
                                                startingCash: Money.dollars(90_000_000)))
        for _ in 0..<10 {
            engine.advance(ticks: Fixtures.ticksPerDay)
            try manager.save(engine.state, slot: "cycle")
            engine = SimulationEngine(state: try manager.load(slot: "cycle").state,
                                      systems: GamePipeline.standard(), catalog: catalog)
        }
        let straight = SimulationEngine(state: Fixtures.newState(seed: 12),
                                        systems: GamePipeline.standard(), catalog: catalog)
        _ = straight.applyNow(FoundAirlineCommand(airlineName: "Cycler", kind: .player,
                                                  homeAirport: "ARN",
                                                  startingCash: Money.dollars(90_000_000)))
        straight.advance(ticks: Fixtures.ticksPerDay * 10)
        #expect(engine.state == straight.state)
    }
}

@Suite("Migrations")
struct MigrationTests {
    /// Builds a synthetic v9 save: today's payload with the progression
    /// slice stripped and the envelope version set to 9 (checksum intact).
    static func v9Fixture(from state: GameState) throws -> Data {
        let codec = JSONSaveCodec()
        let data = try codec.encode(state)
        var envelopeTree = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let payloadB64 = envelopeTree["payload"] as! String
        var payloadTree = try JSONSerialization.jsonObject(
            with: Data(base64Encoded: payloadB64)!) as! [String: Any]
        payloadTree.removeValue(forKey: "progression")
        let newPayload = try JSONSerialization.data(withJSONObject: payloadTree)
        envelopeTree["payload"] = newPayload.base64EncodedString()
        envelopeTree["formatVersion"] = 9
        envelopeTree["checksum"] = NSNumber(value: StableHash.fnv1a(newPayload))
        return try JSONSerialization.data(withJSONObject: envelopeTree)
    }

    @Test func v9SaveMigratesAndRuns() throws {
        let (engine, _, _) = try DemandFixtures.market(fare: Money.dollars(129))
        engine.advance(ticks: Fixtures.ticksPerDay * 10)
        let v9 = try Self.v9Fixture(from: engine.state)

        let migrated = try JSONSaveCodec().decode(v9)
        // The migrated world matches except for a fresh progression slice.
        #expect(migrated.progression == ProgressionState())
        #expect(migrated.airlines == engine.state.airlines)
        #expect(migrated.clock == engine.state.clock)

        // And it RUNS: continue a migrated world without violations.
        let resumed = SimulationEngine(state: migrated,
                                       systems: GamePipeline.standard(),
                                       catalog: engine.catalog)
        resumed.advance(ticks: Fixtures.ticksPerDay * 20)
        #expect(resumed.state.integrityViolations().isEmpty)
        #expect(resumed.state.progression.counters.flightsCompleted > 0)
    }

    @Test func preChainVersionsRefuseHonestly() throws {
        let (engine, _, _) = try DemandFixtures.market(fare: Money.dollars(129))
        let codec = JSONSaveCodec()
        let data = try codec.encode(engine.state)
        let v8 = String(data: data, encoding: .utf8)!
            .replacingOccurrences(of: "\"formatVersion\":\(SaveFormat.currentVersion)",
                                  with: "\"formatVersion\":8")
        #expect(throws: SaveError.unsupportedVersion(8)) {
            _ = try codec.decode(v8.data(using: .utf8)!)
        }
        #expect(MigrationChain.standard.minimumSupportedVersion == 9)
    }

    @Test func chainContiguityComputed() {
        struct Fake: SaveMigration {
            let fromVersion: Int
            func migrate(_ payload: inout [String: Any]) throws {}
        }
        // Gap: only from currentVersion-3 registered -> minimum stays current-0.
        let gappy = MigrationChain([Fake(fromVersion: SaveFormat.currentVersion - 3)])
        #expect(gappy.minimumSupportedVersion == SaveFormat.currentVersion)
        let contiguous = MigrationChain([
            Fake(fromVersion: SaveFormat.currentVersion - 1),
            Fake(fromVersion: SaveFormat.currentVersion - 2),
        ])
        #expect(contiguous.minimumSupportedVersion == SaveFormat.currentVersion - 2)
    }
}

@Suite("Session autosave")
struct SessionAutosaveTests {
    @Test func autosaveWritesDuringFastForward() async throws {
        let root = SaveStoreTests.scratch()
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = try ContentCatalog.loadBundled()
        let manager = SaveManager(store: FileSaveStore(rootDirectory: root))
        let session = GameSession(state: Fixtures.newState(),
                                  systems: GamePipeline.standard(), catalog: catalog)
        await session.attachSaveManager(manager, autosaveSlot: "auto",
                                        autosaveEveryGameDays: 5)
        _ = await session.submit(FoundAirlineCommand(
            airlineName: "AutoSaver", kind: .player, homeAirport: "ARN",
            startingCash: Money.dollars(50_000_000)))
        await session.advance(ticks: Fixtures.ticksPerDay * 12)

        let loaded = try manager.load(slot: "auto")
        #expect(loaded.state.airlines.values.contains { $0.name == "AutoSaver" })
        // Autosave lags at most the autosave window.
        let nowDay = await session.snapshot.clock.now.dayIndex
        let behindDays = nowDay - loaded.state.clock.now.dayIndex
        #expect(behindDays <= 5)
        let saveError = await session.lastSaveError
        #expect(saveError == nil)

        let health = await session.saveHealth
        #expect(health == SaveHealth(consecutiveFailures: 0, lastFailure: nil,
                                     lastAttempt: .autosave))

        // Explicit save captures the exact snapshot.
        try await session.saveNow(slot: "manual")
        let manual = try manager.load(slot: "manual")
        let snapshot = await session.snapshot
        #expect(manual.state == snapshot)
    }
}

@Suite("Save health")
struct SaveHealthTests {
    /// A failing autosave reaches the app (CORE-01): the session counts the
    /// failures, publishes them, and recovers on the next success.
    @Test func failingAutosaveIsPublishedAndRecovers() async throws {
        let parent = SaveStoreTests.scratch()
        defer { try? FileManager.default.removeItem(at: parent) }
        // A regular file where the saves directory should be: every
        // `createDirectory` throws.
        let root = parent.appendingPathComponent("saves")
        try Data("occupied".utf8).write(to: root)
        let catalog = try ContentCatalog.loadBundled()
        let session = GameSession(state: Fixtures.newState(),
                                  systems: GamePipeline.standard(), catalog: catalog)
        await session.attachSaveManager(SaveManager(store: FileSaveStore(rootDirectory: root)),
                                        autosaveSlot: "auto", autosaveEveryGameDays: 1)
        _ = await session.submit(FoundAirlineCommand(
            airlineName: "Unsaved", kind: .player, homeAirport: "ARN",
            startingCash: Money.dollars(50_000_000)))
        var updates = await session.saveHealthUpdates().makeAsyncIterator()
        #expect(await updates.next() == .healthy)

        await session.advance(ticks: Fixtures.ticksPerDay * 2)
        let failing = await session.saveHealth
        #expect(failing.consecutiveFailures == 2)
        #expect(failing.needsAttention)
        #expect(failing.lastAttempt == .autosave)
        #expect(failing.lastFailure?.kind == .other)
        #expect(await session.lastSaveError != nil)
        // Newest-only buffering: the stream holds where things stand.
        #expect(await updates.next() == failing)

        try FileManager.default.removeItem(at: root)
        await session.advance(ticks: Fixtures.ticksPerDay)
        #expect(await session.saveHealth.isFailing == false)
        #expect(await session.lastSaveError == nil)
        #expect(await updates.next()?.isFailing == false)
    }

    /// The advice follows the cause (CORE-08): storage advice only for a
    /// full disk, and a refusal no retry can fix says so at once.
    @Test func failuresAreClassifiedByWhatThePlayerCanDo() {
        let full = SaveFailure(POSIXError(.ENOSPC))
        #expect(full.kind == .storageFull)
        #expect(full.advice.contains("storage"))
        #expect(full.retryCanHelp)

        let wrapped = SaveFailure(NSError(domain: NSCocoaErrorDomain, code: 1, userInfo: [
            NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))]))
        #expect(wrapped.kind == .storageFull)

        let integrity = SaveFailure(SaveError.failedIntegrityCheck)
        #expect(integrity.kind == .integrity)
        #expect(!integrity.advice.contains("storage"))
        #expect(!integrity.retryCanHelp)
        let health = SaveHealth.healthy.recording(SaveError.failedIntegrityCheck, attempt: .autosave)
        #expect(health.needsAttention, "One integrity refusal is already the whole story")

        let blip = SaveHealth.healthy.recording(POSIXError(.EIO), attempt: .autosave)
        #expect(!blip.needsAttention, "One ordinary failure may be a blip")
        #expect(blip.recording(POSIXError(.EIO), attempt: .autosave).needsAttention)
        #expect(blip.recording(nil, attempt: .explicit).isFailing == false)
    }
}
