import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Crash-safe file persistence (docs/PERSISTENCE_ARCHITECTURE.md §2–§4):
/// per-slot directories holding `current.aesave` plus two rolled backups, a
/// once-a-day restore point, and a `meta.json` for the load screen. The
/// write protocol is tmp → fsync → rotate → atomic rename → directory fsync,
/// so a kill at any step leaves at least one intact prior save.
public final class FileSaveStore: Sendable {
    public static let currentName = "current.aesave"
    public static let backupNames = ["backup-1.aesave", "backup-2.aesave"]
    /// A generation refreshed at most once per real day.
    ///
    /// The rolled backups are written by every autosave — once a game day,
    /// 22.5 real seconds apart at 16x — so both are under a minute old. They
    /// protect against a torn write and nothing else: a bad state that still
    /// passes the load checks reaches all three generations within about 45
    /// seconds of play. This one is older on purpose.
    public static let dailyName = "daily.aesave"
    public static let metaName = "meta.json"
    /// Files a recovery moved out of the rotation (`recover`).
    public static let quarantinePrefix = "quarantine-"
    /// How many quarantined files a slot keeps, newest first.
    public static let quarantineLimit = 3
    /// The real time between two refreshes of `dailyName`.
    public static let dailyInterval: TimeInterval = 24 * 60 * 60

    public let rootDirectory: URL

    public init(rootDirectory: URL) {
        self.rootDirectory = rootDirectory
    }

    public func slotDirectory(_ slot: String) -> URL {
        rootDirectory.appendingPathComponent("slot-\(slot)", isDirectory: true)
    }

    /// Atomic save with backup rotation.
    public func save(_ data: Data, slot: String, meta: SlotMeta) throws {
        try validate(slot: slot)
        let fm = FileManager.default
        let directory = slotDirectory(slot)
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        // 1. Write + fsync the temp file.
        let tmp = directory.appendingPathComponent("current.aesave.tmp")
        defer { try? fm.removeItem(at: tmp) }
        try Self.writeSynchronized(data, to: tmp)

        // 2. Rotate: backup-1 -> backup-2, current -> backup-1 (renames are
        //    atomic on APFS/ext4; missing sources are fine).
        let current = directory.appendingPathComponent(Self.currentName)
        let backup1 = directory.appendingPathComponent(Self.backupNames[0])
        let backup2 = directory.appendingPathComponent(Self.backupNames[1])
        try rotateIfPresent(backup1, to: backup2)
        try rotateIfPresent(current, to: backup1)

        // 3. Atomic promote. The error is the file system's own, so a full
        //    disk reads as one (`SaveFailure`) — the path it used to carry
        //    was for nobody.
        guard rename(tmp.path, current.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }

        // 4. The once-a-day restore point. A bonus: failing to refresh it
        //    must not fail a save that has already landed.
        let now = meta.savedAt ?? Date()
        if isDailyDue(in: directory, now: now) {
            try? writeDaily(data, in: directory, now: now)
        }

        // 5. Metadata last. Atomic, because it is no longer cosmetic: its
        //    `savedAt` anchors offline catch-up and the menu row is built
        //    from it. A plain write could leave a truncated file (the menu
        //    showed "Save <uuid>" and no catch-up ran); a failed one left
        //    the *previous* save's meta in place, so catch-up credited time
        //    from the wrong moment. Better no meta than a wrong one.
        do {
            try Self.writeMeta(meta, in: directory)
        } catch {
            try? fm.removeItem(at: directory.appendingPathComponent(Self.metaName))
        }

        // 6. Make the renames themselves durable: fsyncing the file covers
        //    its bytes, not the directory entry that names it.
        Self.synchronizeDirectory(directory)
    }

    /// Moves the meta's `savedAt` forward without writing a new generation.
    ///
    /// For a save that was skipped because nothing changed since the last
    /// one: the generation on disk is already the world on screen, but the
    /// player has been in it until now, not until it was written. Without
    /// this a cold relaunch measured the absence from the old timestamp and
    /// credited time spent playing as time away. Never moves it backwards,
    /// and never rotates the backups. No-op without a meta to amend.
    public func touchMeta(slot: String, savedAt: Date) throws {
        try validate(slot: slot)
        guard let old = meta(slot: slot) else { return }
        if let previous = old.savedAt, previous >= savedAt { return }
        let touched = SlotMeta(airlineName: old.airlineName,
                               gameDateDescription: old.gameDateDescription,
                               netWorthCents: old.netWorthCents,
                               savedAtTick: old.savedAtTick, era: old.era,
                               savedAt: savedAt)
        try Self.writeMeta(touched, in: slotDirectory(slot))
    }

    /// Save file candidates, newest first: current, the backups, then the
    /// daily restore point (generation 3).
    public func candidates(slot: String) -> [(generation: Int, url: URL)] {
        let directory = slotDirectory(slot)
        var result: [(Int, URL)] = [(0, directory.appendingPathComponent(Self.currentName))]
        for (index, name) in Self.backupNames.enumerated() {
            result.append((index + 1, directory.appendingPathComponent(name)))
        }
        result.append((Self.backupNames.count + 1, directory.appendingPathComponent(Self.dailyName)))
        return result.filter { FileManager.default.fileExists(atPath: $0.1.path) }
    }

    /// Files a recovery set aside, oldest first.
    public func quarantined(slot: String) -> [URL] {
        let directory = slotDirectory(slot)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(Self.quarantinePrefix) }.sorted()
            .map { directory.appendingPathComponent($0) }
    }

    /// After a load that had to fall back past broken generations: takes
    /// them out of the rotation and moves the good ones up.
    ///
    /// Without this the next autosave rotated the file that had just failed
    /// to load into `backup-1`, and the one after into `backup-2` — so for
    /// two saves the slot had one good backup instead of two, and a save
    /// that failed only because *this* build could not read it (a decoding
    /// regression, fixed in the next update) fell out of the rotation for
    /// good. Quarantined files are kept, never loaded, and pruned to the
    /// newest `quarantineLimit`.
    ///
    /// Best effort: a recovery that cannot rename leaves the slot as it was,
    /// which is no worse than before. `meta` replaces the broken
    /// generation's metadata, which described a world that no longer loads.
    public func recover(slot: String, failedGenerations: [Int], loadedGeneration: Int,
                        loadedData: Data, meta: SlotMeta, at now: Date = Date()) {
        guard (try? validate(slot: slot)) != nil, !failedGenerations.isEmpty else { return }
        let fm = FileManager.default
        let directory = slotDirectory(slot)
        let rotation = ([Self.currentName] + Self.backupNames)
            .map { directory.appendingPathComponent($0) }
        let stamp = Int64(max(0, now.timeIntervalSince1970))
        var quarantinedAll = true
        // `quarantine-<seconds>-<sequence>-g<generation>`: sorts oldest
        // first by name, and two recoveries in one second never collide.
        var sequence = quarantined(slot: slot).compactMap { url -> Int? in
            let parts = url.lastPathComponent.split(separator: "-")
            return parts.count >= 4 ? Int(parts[2]) : nil
        }.max() ?? 0
        for generation in failedGenerations where rotation.indices.contains(generation) {
            sequence += 1
            let target = directory.appendingPathComponent(
                "\(Self.quarantinePrefix)\(stamp)-\(Self.padded(sequence))-g\(generation).aesave")
            if rename(rotation[generation].path, target.path) != 0, errno != ENOENT {
                quarantinedAll = false
            }
        }
        if quarantinedAll {
            // Move the survivors up, oldest last, so the slot reads as a
            // healthy rotation again and the next save keeps two good backups.
            let survivors = rotation.filter { fm.fileExists(atPath: $0.path) }
            for (index, url) in survivors.enumerated() where url != rotation[index] {
                _ = rename(url.path, rotation[index].path)
            }
            if survivors.isEmpty, loadedGeneration >= rotation.count {
                // Restored from the daily point: it stays, and a copy becomes
                // the current generation.
                let tmp = directory.appendingPathComponent("current.aesave.tmp")
                if (try? Self.writeSynchronized(loadedData, to: tmp)) != nil {
                    _ = rename(tmp.path, rotation[0].path)
                }
                try? fm.removeItem(at: tmp)
            }
            try? Self.writeMeta(meta, in: directory)
        }
        for stale in quarantined(slot: slot).dropLast(Self.quarantineLimit) {
            try? fm.removeItem(at: stale)
        }
        Self.synchronizeDirectory(directory)
    }

    public func meta(slot: String) -> SlotMeta? {
        let url = slotDirectory(slot).appendingPathComponent(Self.metaName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(SlotMeta.self, from: data)
    }

    /// Slots present on disk (directory names `slot-<name>`), sorted by
    /// name. The menu orders them by recency itself, from the meta.
    public func slots() -> [String] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: rootDirectory.path)
        else { return [] }
        return entries.compactMap { name -> String? in
            guard name.hasPrefix("slot-") else { return nil }
            let slot = String(name.dropFirst(5))
            guard (try? validate(slot: slot)) != nil, !candidates(slot: slot).isEmpty else { return nil }
            return slot
        }.sorted()
    }

    public func deleteSlot(_ slot: String) throws {
        try validate(slot: slot)
        try FileManager.default.removeItem(at: slotDirectory(slot))
    }

    fileprivate func validate(slot: String) throws {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
        guard !slot.isEmpty, slot.unicodeScalars.allSatisfy(allowed.contains) else {
            throw SaveError.corruptPayload("Invalid campaign identifier")
        }
    }

    private func rotateIfPresent(_ source: URL, to destination: URL) throws {
        guard rename(source.path, destination.path) != 0 else { return }
        let code = errno
        guard code != ENOENT else { return }
        throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }

    /// Whether the daily point is missing or a real day old. Measured both
    /// ways: a clock set back a year must not freeze it for a year.
    private func isDailyDue(in directory: URL, now: Date) -> Bool {
        let url = directory.appendingPathComponent(Self.dailyName)
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let stamp = attributes[.modificationDate] as? Date else { return true }
        return abs(now.timeIntervalSince(stamp)) >= Self.dailyInterval
    }

    private func writeDaily(_ data: Data, in directory: URL, now: Date) throws {
        let fm = FileManager.default
        let tmp = directory.appendingPathComponent("daily.aesave.tmp")
        defer { try? fm.removeItem(at: tmp) }
        try Self.writeSynchronized(data, to: tmp)
        // The file's own date is the refresh stamp: the save's clock, not
        // the file system's, so it means the same thing in a test.
        try fm.setAttributes([.modificationDate: now], ofItemAtPath: tmp.path)
        let daily = directory.appendingPathComponent(Self.dailyName)
        guard rename(tmp.path, daily.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func writeSynchronized(_ data: Data, to url: URL) throws {
        try data.write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
    }

    private static func writeMeta(_ meta: SlotMeta, in directory: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(meta).write(to: directory.appendingPathComponent(metaName),
                                       options: .atomic)
    }

    private static func padded(_ value: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, 6 - digits.count)) + digits
    }

    private static func synchronizeDirectory(_ directory: URL) {
        let descriptor = open(directory.path, O_RDONLY)
        guard descriptor >= 0 else { return }
        _ = fsync(descriptor)
        _ = close(descriptor)
    }
}

/// Load-screen metadata; cosmetic and derivable from the save itself.
public struct SlotMeta: Equatable, Codable, Sendable {
    public let airlineName: String
    public let gameDateDescription: String
    public let netWorthCents: Int64
    public let savedAtTick: Int64
    public let era: String
    /// The wall-clock moment this generation was written: where offline
    /// catch-up measures an absence from when a campaign is opened from the
    /// menu. Persistence metadata, the one place Core may read the real clock
    /// (docs/TECHNICAL_STANDARDS.md §3) — it never enters the simulation,
    /// only the length of time handed to `GameSession.catchUp`. Nil in a
    /// meta file written before it, which simply earns no catch-up.
    public let savedAt: Date?

    public init(airlineName: String, gameDateDescription: String,
                netWorthCents: Int64, savedAtTick: Int64, era: String,
                savedAt: Date? = nil) {
        self.airlineName = airlineName
        self.gameDateDescription = gameDateDescription
        self.netWorthCents = netWorthCents
        self.savedAtTick = savedAtTick
        self.era = era
        self.savedAt = savedAt
    }

    /// The game date `gameDateDescription` records, for a UI that formats
    /// dates its own way rather than showing the stored `2031-04-07`. Nil
    /// for a description that is not in that shape.
    public var gameDay: (year: Int, month: Int, day: Int)? {
        let parts = gameDateDescription.split(separator: "-")
        guard parts.count == 3, let year = Int(parts[0]), let month = Int(parts[1]),
              let day = Int(parts[2]), (1...12).contains(month), (1...31).contains(day)
        else { return nil }
        return (year, month, day)
    }
}

/// The result of a slot load: which generation actually loaded, so the UI
/// can be honest about recovered backups (docs/PERSISTENCE_ARCHITECTURE §6).
public struct LoadResult: Sendable {
    public let state: GameState
    /// 0 = current save; 1/2 = recovered from that backup generation.
    public let generation: Int
}

/// Orchestrates codec + store + migrations (docs/PERSISTENCE_ARCHITECTURE).
public final class SaveManager: Sendable {
    public let store: FileSaveStore
    public let codec: JSONSaveCodec

    /// The default codec checks saves against the shipped content and stamps
    /// its version: the app's saves are always played on the shipped
    /// catalog, so that is what a save must resolve against before the
    /// simulation is handed it (see `JSONSaveCodec.catalog`). Tests and tools
    /// on synthetic content pass a codec carrying their own catalog, or none.
    public init(store: FileSaveStore,
                codec: JSONSaveCodec = JSONSaveCodec(catalog: ContentCatalog.shipped)) {
        self.store = store
        self.codec = codec
    }

    public func save(_ state: GameState, slot: String, at now: Date = Date()) throws {
        try validate(state)
        let data = try codec.encode(state)
        try store.save(data, slot: slot, meta: Self.meta(for: state, savedAt: now))
    }

    /// Everything a state must pass before it is written anywhere: the
    /// checks the loader will run on it. Export asks this too, so the
    /// player's escape hatch never produces a file import would refuse.
    public func validate(_ state: GameState) throws {
        // Loading refuses a state with integrity violations, but saving never
        // asked — and the engine's own per-tick check is an `assert`, compiled
        // out of Release. One broken invariant would have been written as the
        // current save and rotated through both backups within three
        // autosaves, leaving nothing that loads. Refuse it here instead, so
        // the generations already on disk survive.
        guard state.isLoadable else { throw SaveError.failedIntegrityCheck }
        // Same rule for content: never write over good generations a save
        // the loader would refuse.
        if let catalog = codec.catalog {
            let missing = state.unknownContentCodes(in: catalog)
            guard missing.isEmpty else { throw SaveError.missingContent(missing) }
        }
    }

    /// Tries current, then backups, then the daily point; the first intact
    /// generation wins. A win past broken generations takes them out of the
    /// rotation (`FileSaveStore.recover`).
    public func load(slot: String) throws -> LoadResult {
        try store.validate(slot: slot)
        var lastError: Error = SaveError.corruptPayload("This airline has no save files left.")
        var failed: [Int] = []
        for (generation, url) in store.candidates(slot: slot) {
            do {
                let data = try Data(contentsOf: url)
                let state = try codec.decode(data)
                if !failed.isEmpty {
                    store.recover(slot: slot, failedGenerations: failed,
                                  loadedGeneration: generation, loadedData: data,
                                  meta: Self.meta(for: state))
                }
                return LoadResult(state: state, generation: generation)
            } catch SaveError.unsupportedVersion(let version) where version > SaveFormat.currentVersion {
                // Never open an older backup and subsequently overwrite a
                // campaign that requires a newer app version.
                throw SaveError.unsupportedVersion(version)
            } catch SaveError.missingContent(let codes) {
                // The same situation without a format bump: a newer content
                // build (TestFlight added an aircraft, the tester bought one,
                // then went back to the App Store build). Falling back would
                // open a backup from before the purchase and overwrite the
                // newer save two autosaves later.
                throw SaveError.missingContent(codes)
            } catch {
                lastError = error
                failed.append(generation)
            }
        }
        throw lastError
    }

    static func meta(for state: GameState, savedAt: Date? = nil) -> SlotMeta {
        let date = state.currentDate
        let player = state.playerAirline
        let netWorth = player.map { airline in
            CreditMath.assets(of: airline.id, state: state)
                - CreditMath.totalDebt(of: airline)
        } ?? .zero
        return SlotMeta(
            airlineName: player?.name ?? "—",
            gameDateDescription: String(format: "%04d-%02d-%02d", date.year, date.month, date.day),
            netWorthCents: netWorth.cents,
            savedAtTick: state.clock.tickCount,
            era: "\(state.progression.era)",
            savedAt: savedAt)
    }
}
