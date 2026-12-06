# Audit: core-persistence

## Summary
The save core holds up. The atomic tmp → fsync → rotate → rename protocol works, the migration chain v9→v17 has a test for every step, the content check keeps saves that name unknown codes from crashing, and the command queue is gone (`submit` applies at once). I found no P0. All 54 persistence, session and catch-up tests pass on Linux (Swift 6.0.3). Scratch probes I ran in /tmp confirmed CORE-02 and CORE-04.
The real risks are silent save failure (the periodic autosave error is never shown), backup rotation that pushes corrupt generations into the backup slots after a recovery, and raw Swift `DecodingError` text shown to players.
Force-unwrap / precondition sweep: I reviewed all ~60 `!` / `try!` / `precondition` / `fatalError` sites in `AirlineEmpireCore/Sources/AirlineEmpireCore`. Every one is either "validate → apply", a lookup by a key from the same dictionary, or guarded by the decode-time `isLoadable` + `unknownContentCodes` checks. The one hardening gap is CORE-11. The tool targets (`AERivalProbe`, `AEAdvice`…) use `fatalError`/`!` on purpose and are not shipped.

| ID | Sev | Where | Confidence |
|---|---|---|---|
| CORE-01 | P1 | `AirlineEmpireCore/Sources/AirlineEmpireCore/Session/GameSession.swift:32,153-166`; `AirlineEmpireApp/Sources/App/GameController.swift:856-883` | High |
| CORE-02 | P2 | `AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveEnvelope.swift:125,147,165,74` | High (reproduced) |
| CORE-03 | P2 | `AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveStore.swift:183-200` (`SaveManager.load`) | High (reproduced) |
| CORE-04 | P2 | `AirlineEmpireApp/Sources/App/GameController.swift:549-570` | High |
| CORE-05 | P3 | `AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveStore.swift:191-198` | High |
| CORE-06 | P3 | `AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveStore.swift:56-59` | High |
| CORE-07 | P3 | `AirlineEmpireApp/Sources/App/GameController.swift:557-562,773-777` | Medium |
| CORE-08 | P3 | `AirlineEmpireApp/Sources/Screens/OperationsView.swift:996` | High |
| CORE-09 | P3 | `AirlineEmpireApp/Sources/App/GameController.swift:664-672` | High |
| CORE-10 | P3 | `AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveStore.swift:79-88`; `AirlineEmpireApp/Sources/Screens/NewGameView.swift:679,684` | High |
| CORE-11 | P3 | `AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveEnvelope.swift:215-223`; `Simulation/SimEvent.swift:162`; `Domain/Ledger.swift:56` | High |
| CORE-12 | P3 | `AirlineEmpireApp/Sources/App/GameController.swift:143-148,773-785` | Medium |
| CORE-13 | P3 | `AirlineEmpireApp/Sources/App/GameController.swift:778-784,809-813` | Medium |
| CORE-14 | P3 | `AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveStore.swift:29-60` | Medium |
| CORE-15 | P3 | `AirlineEmpireApp/Sources/App/GameController.swift:586-587` + `SaveStore.swift:43-49` | High |
| CORE-16 | P3 | `AirlineEmpireCore/Tests/AirlineEmpireCoreTests/LiveryMigrationTests.swift:16-38` | High |

---

### CORE-01 · P1 · A failing autosave is never shown; one bad tick can silently cost every minute played after it
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Session/GameSession.swift:32` (`lastSaveError`), `:153-166` (`autosaveIfDue`); `AirlineEmpireApp/Sources/App/GameController.swift:856-883`; `AirlineEmpireCore/Sources/AirlineEmpireCore/Simulation/SimulationEngine.swift:95` (integrity `assert`, compiled out of Release); `SaveStore.swift:162-171` (`SaveManager.save` refuses `!isLoadable`).
- **What:** The app autosaves every game day (`autosaveEveryGameDays: 1`, GameController.swift:587/645/760) inside the session. A failure there only sets `GameSession.lastSaveError`, and nothing in the app reads it (`grep lastSaveError AirlineEmpireApp` returns nothing). `quietSaveFailure` is set only by the scene-phase background save. The worst trigger: the per-tick integrity check is an `assert`, so in Release a state with one integrity violation keeps running. `SaveManager.save` then (correctly) refuses every save. The player keeps playing with no signal while in the app, and every autosave fails. On the next launch they get the last good save, which can be hours old. A full disk produces the same silence.
- **Repro:** test or debug hook: inject a route that lists a missing aircraft into the running engine, run 16x for a few game days. `session.lastSaveError` is non-nil, while `controller.quietSaveFailure` and `lastSaveOutcome` stay nil and Settings shows nothing.
- **Fix:** (1) Core: publish the failure. Expose `public var lastSaveError` through a `saveFailures()` AsyncStream, or return it from `pump`/`advance` as part of the publish. Either is fine. (2) App: in `refresh()` (or the stream consumer), copy it into `quietSaveFailure`, and clear it when a later autosave succeeds. (3) After a second consecutive failure, show a non-modal banner ("Your progress is not being saved"), because the Settings caption alone is not seen in time. Keep the refusal itself: it protects the generations already on disk.
- **Test:** Core `SessionAutosaveTests`: attach a `SaveManager` whose root is a regular file (so `createDirectory` throws), advance two days, and expect `lastSaveError != nil` and a value on the new stream. App XCTest: controller with an unwritable `savesDirectory`, then `quietSaveFailure != nil` after one game day at 16x.
- **Confidence:** High (code paths). Medium on how often it happens in practice.

### CORE-02 · P2 · Import and load errors show the player raw Swift `DecodingError` dumps
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveEnvelope.swift:125` (`"Envelope undecodable: \(error)"`), `:147` (`"Migration failed: \(error)"`), `:165` (`"State undecodable: \(error)"`); `errorDescription` returns the reason verbatim at `:74`. Shown by `AirlineEmpireApp/Sources/Screens/NewGameView.swift:93-104` (`importFailure = error.localizedDescription`).
- **What:** I reproduced it in a scratch test. Importing a non-save file shows the alert text `Envelope undecodable: dataCorrupted(Swift.DecodingError.Context(codingPath: [], debugDescription: "The given data was not valid JSON.", underlyingError: nil))`. A JSON file that is not a save shows `…keyNotFound(CodingKeys(stringValue: "magic"…`.
- **Fix:** Keep the technical detail out of the user text. Add `case undecodable(detail: String)` (or reuse `.corruptPayload` with a fixed message) whose `errorDescription` is "This file is not an Airline Empire save, or it is damaged." Keep `detail` for logs and debug only. Do the same for the migration and state cases.
- **Test:** Core `PersistenceTests`: decode `Data("hello".utf8)` and `{"a":1}`, then expect `errorDescription` not to contain "DecodingError", "Envelope" or "CodingKeys".
- **Confidence:** High (reproduced).

### CORE-03 · P2 · Recovering from a backup rotates the corrupt generation into the backups (and the fallback can quietly drop a newer save)
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveStore.swift:183-200` (`SaveManager.load`), `:48-49` (rotation in `FileSaveStore.save`).
- **What:** When `current` (or `backup-1`) fails to decode, `load` returns an older generation. The game then autosaves to the same slot, and the rotation moves the unloadable file into `backup-1`. I reproduced this: after three saves I corrupted `current`, loaded (generation 1), saved once, and `backup-1` no longer decoded. For the next two saves the slot has one good backup instead of two. A second problem: if `current` failed only because of a decoding regression in a new build (a valid save that this build cannot read), the save falls out of the rotation after two autosaves. A later fix could no longer recover it.
- **Fix:** In `SaveManager.load`, when the winning `generation > 0`, move each newer candidate that failed to `slot-x/quarantine-<generation>-<timestamp>.aesave` and stop the rotation from touching it. Two ways: add `FileSaveStore.quarantine(slot:generation:)`, or let `rotateIfPresent` skip a file that is known bad. Keep at most one or two quarantined files.
- **Test:** Core `SaveStoreTests`: three saves, then garbage in `current`, then `load` (generation 1), then one `save`. Expect `backup-1` and `backup-2` to both decode and a quarantine file to exist.
- **Confidence:** High (reproduced).

### CORE-04 · P2 · Loading a slot ignores the real error and runs synchronously on the main actor
- **Where:** `AirlineEmpireApp/Sources/App/GameController.swift:549-570`.
- **What:** (a) Every failure shows "That save could not be opened. It may have been written by a newer version of the game.", including checksum damage, a corrupt payload and `missingContent`. `SaveError` already has accurate text for each of these (`SaveEnvelope.swift:69-77`). (b) The file read, envelope decode, JSONSerialization migration, full `JSONDecoder` decode and `ContentCatalog.loadBundled()` all run inline on the main actor when the player taps Continue. `importCampaign` was moved off the main actor for exactly this freeze (`:681-686`), but slot loading was not.
- **Fix:** Follow `importCampaign`: run `manager.load(slot:)`, the meta read and `ContentCatalog.loadBundled()` in `Task.detached(priority: .userInitiated)`. Show the existing importing overlay (or a `isLoading` flag) while it runs. On failure, set `startupFailure = (error as? LocalizedError)?.errorDescription ?? generic`.
- **Test:** App XCTest: write garbage into all three generations of a slot under a temp `savesDirectory`, call `loadGame(slot:)`, and expect `startupFailure` to contain "damaged". A second case writes a v99 envelope and expects "unsupported format".
- **Confidence:** High.

### CORE-05 · P3 · The backup fallback continues past `missingContent` (a save from a newer content build)
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveStore.swift:191-198`.
- **What:** `load` stops on `unsupportedVersion(>current)`, so an older build never opens an old backup and then overwrites a newer save. `missingContent` is the same situation without a format bump: a TestFlight build adds an aircraft type, the tester buys one, then goes back to the App Store build. `current` and `backup-1` are refused, `backup-2` (from before the purchase) loads, and two autosaves later the newer save is gone.
- **Fix:** Add `catch SaveError.missingContent(let codes) where generation == 0 { throw SaveError.missingContent(codes) }`, or rethrow it for any generation.
- **Test:** `SaveStoreTests`: save with a catalog that has the extra type, then load with the shipped catalog. Expect `missingContent` to be thrown and no generation to be loaded.
- **Confidence:** High (code). Low likelihood outside TestFlight.

### CORE-06 · P3 · `meta.json` is written non-atomically with `try?`, yet catch-up and the menu now depend on it
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveStore.swift:56-59`. Read at `:72-76` and `AirlineEmpireApp/Sources/App/GameController.swift:560-562`.
- **What:** The comment calls meta "cosmetic", but `SlotMeta.savedAt` is now the offline catch-up anchor, and the menu row comes from it. `Data.write(to:)` without `.atomic` can leave a truncated file, which decodes as nil: the menu shows "Save <uuid>" and no catch-up runs. A failed write (swallowed by `try?`) leaves the previous meta in place: the menu shows the wrong date and catch-up credits time from the previous save (capped at 7 game days).
- **Fix:** `.write(to: url, options: .atomic)`. Better, also put `savedAt` in the `SaveEnvelope` (optional field, no format bump needed for the envelope) so that catch-up never depends on the derivable file.
- **Test:** `SaveStoreTests`: after `save`, no `meta.json.*` temp file is left. Truncate `meta.json` and expect the slot to still list and load.
- **Confidence:** High.

### CORE-07 · P3 · The catch-up anchor is "last save", not "left the app"
- **Where:** `AirlineEmpireApp/Sources/App/GameController.swift:557-562` (anchor = `meta.savedAt`), `:773-777` (background save skipped when the mark is unchanged).
- **What:** (a) A player opens a campaign, keeps it paused for an hour while browsing screens, then force-quits. The `.inactive` save is skipped because tick and event count did not change, so `savedAt` is an hour old and the next load credits that hour as time away (about 3 game hours). (b) After an in-memory return (`sceneDidBecomeActive` → `catchUp`), a crash or OOM before the next save reloads the slot and credits the same absence a second time from the old `savedAt`.
- **Fix:** When `saveOnBackground` skips the state write, still refresh the timestamp with a new `FileSaveStore.touchMeta(slot:savedAt:)` (atomic). After `catchUp` returns `ticksRun > 0`, call `saveNow` so the anchor moves past the credited absence.
- **Test:** App XCTest with an injected clock: paused game, wait, `.inactive` → `meta.savedAt` is updated. Core: catch-up followed by a save gives a second `catchUp` from the new meta zero ticks.
- **Confidence:** Medium.

### CORE-08 · P3 · Save-failure copy always blames storage
- **Where:** `AirlineEmpireApp/Sources/Screens/OperationsView.swift:996` and `GameController.swift:877`.
- **What:** Every failed "Save now" gets " … Free some device storage and try Save now again." appended, including the integrity refusal ("The game state failed its integrity check…"), where freeing storage cannot help and retrying will fail every time.
- **Fix:** Pick the suffix from the error: storage advice only for `POSIXError(.ENOSPC)` or `CocoaError(.fileWriteOutOfSpace)`. For `.corruptPayload`, use "Export a backup and contact support" (exporting works, see CORE-09).
- **Test:** UI/unit test that the text for an integrity `SaveError` does not contain "storage".
- **Confidence:** High.

### CORE-09 · P3 · Export writes a backup that import will refuse
- **Where:** `AirlineEmpireApp/Sources/App/GameController.swift:664-672`.
- **What:** `exportCampaign` encodes without the checks `SaveManager.save` runs (`isLoadable`, `unknownContentCodes`, `SaveStore.swift:162-177`). During a CORE-01 situation, the player's only escape hatch produces a file that `importCampaign` rejects.
- **Fix:** Move the two checks into a `SaveManager.validate(_:)` (or `JSONSaveCodec.encodeChecked`), call it from export, and report the failure honestly. Optionally export anyway with a warning, since a support build might repair it.
- **Test:** Core: `validate` throws for a state with an integrity violation. App: export of such a state throws.
- **Confidence:** High.

### CORE-10 · P3 · Menu slot list in random order, raw identifiers and ISO dates
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveStore.swift:79-88` (`slots()` sorted by name, which is a UUID); `AirlineEmpireApp/Sources/Screens/NewGameView.swift:679` (`"Save \(entry.slot)"` shows a UUID when meta is missing), `:684` (`gameDateDescription` is `%04d-%02d-%02d`, `SaveStore.swift:211`).
- **What:** For Pro players with several airlines, the "Your airlines" order is arbitrary rather than most recent first. A slot whose meta is unreadable shows `Save 3f2a9c…`, and dates appear as `2031-04-07` regardless of locale.
- **Fix:** In `GameController.availableSlots()`, sort by `meta?.savedAt` descending (nil last). Use `GameController.slotLabel(entry.slot)` as the fallback name. Format the date through `Format.longDate`, either by storing year/month/day in `SlotMeta` or by parsing the string.
- **Test:** App unit test: two slots with different `savedAt`, newest first.
- **Confidence:** High.

### CORE-11 · P3 · Decoded ring capacities are not validated, so an edited import crashes on the first tick
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveEnvelope.swift:215-223` (`isLoadable`); `Simulation/SimEvent.swift:162` (`recent.removeFirst(recent.count - capacity)`); `Domain/Ledger.swift:56`.
- **What:** `capacity` / `recentCapacity` are decoded fields, and their `precondition(> 0)` lives only in `init`. A file with `capacity: -1` passes the checksum (a user can recompute FNV) and `isLoadable`, then traps in `removeFirst` with a negative count on the first event. It requires a hand-edited file, so the only person harmed is the one who edited it, but it is a crash rather than a refusal.
- **Fix:** Add `eventLog.capacity > 0 && ledger.recentCapacity > 0` (and any other decoded capacities) to `isLoadable`.
- **Test:** `PersistenceTests`: patch the payload JSON to `capacity: 0`, re-checksum, and expect `corruptPayload`.
- **Confidence:** High.

### CORE-12 · P3 · "Start again" can resurrect the collapsed save it just deleted
- **Where:** `AirlineEmpireApp/Sources/App/GameController.swift:143-148` (`quitToMenu()` then `deleteSlot`) and `:773-785`.
- **What:** `saveOnBackground` starts a `Task` that captures the old session and slot. If it is still pending when the player taps "Start a new airline" on the game-over screen (for example after pulling Control Centre, which makes the scene `.inactive`), the slot is deleted and then `FileSaveStore.save` recreates the directory (`createDirectory(withIntermediateDirectories:)`). The collapsed airline comes back on the menu, and on the free tier it takes the single slot.
- **Fix:** Track the in-flight save `Task` (`backgroundSaveWork`) and `await` it before `deleteSlot` in `startAgain`. Alternatively, in `save(session:slot:)`, skip the write when `self.session !== session` and the slot is no longer active.
- **Test:** App XCTest: call `saveOnBackground()` then `startAgain(fromCollapsed:)` immediately, let tasks drain, and expect `availableSlots()` not to contain the old slot.
- **Confidence:** Medium (narrow timing window).

### CORE-13 · P3 · A late background-save completion can end a newer background task
- **Where:** `AirlineEmpireApp/Sources/App/GameController.swift:778-784,809-813`.
- **What:** If save A's background time expires (the handler ends A and sets `.invalid`), a later `saveOnBackground` begins task B. When A's `Task` finally finishes, it calls `endBackgroundSave()`, which ends B, so B's save can be suspended mid-write. The atomic write prevents corruption, but the save is lost if the app is then killed.
- **Fix:** Capture the identifier locally: `let id = beginBackgroundTask…`; `Task { …; endBackgroundSave(id) }`, and only end it if `id == backgroundSaveTask`.
- **Test:** Hard to unit test. Review only.
- **Confidence:** Medium (needs a save running past about 30 s).

### CORE-14 · P3 · No directory fsync after the renames
- **Where:** `AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveStore.swift:29-60`.
- **What:** The tmp file is fsynced, but the parent directory is not fsynced after the `rename` calls, so the rename itself is not guaranteed to be durable across a power loss. On APFS this is very unlikely to matter, and the doc comment promises crash safety for process kills, which holds.
- **Fix:** After the step-3 rename, `open(directory, O_RDONLY)` + `fsync` + `close` (guarded `#if canImport(Darwin)` like the existing import).
- **Test:** None practical. Review only.
- **Confidence:** Medium.

### CORE-15 · P3 · Backups never reach further back than about two game days
- **Where:** `AirlineEmpireApp/Sources/App/GameController.swift:586-587,644-645,759-760` (`autosaveEveryGameDays: 1`); `SaveStore.swift:43-49` (two rolled backups).
- **What:** At 16x a game day lasts 22.5 real seconds, so both backups are under a minute old. They protect against a torn write and nothing else. A logic bug, or a bad state that passes `isLoadable`, reaches all three generations within about 45 s of play, and no older restore point exists.
- **Fix:** Add a third, wall-clock-gated generation (`daily.aesave`, refreshed at most once per real day or game month), included in `candidates` after `backup-2`.
- **Test:** `SaveStoreTests`: 10 saves with advancing `now` within one day keep `daily` unchanged, and a save a day later refreshes it.
- **Confidence:** High (design observation).

### CORE-16 · P3 · Test gap: the "v10 save" test is a v17 payload with one key removed
- **Where:** `AirlineEmpireCore/Tests/AirlineEmpireCoreTests/LiveryMigrationTests.swift:16-38`; also `SaveStoreTests.swift:234-248` (the v9 fixture is the same pattern).
- **What:** v10 is the first format that reached real phones, but the test builds its "v10" payload by encoding today's `GameState` and removing only `livery`. Every field added in v11–v17 (marketMoves, rescueDecision, record, hub buildings, feed windows, openedAt) is still present, so a new non-optional field without a migration would pass this test and break real v10 saves. Each step has its own strip test, which covers the known fields, but not an undocumented field added later. There is only one squashed commit in the repo, so I could not check old shapes against history.
- **Fix:** Commit a real v10 (and v12) `.aesave` fixture into `AirlineEmpireCore/Tests/AirlineEmpireCoreTests/Fixtures` (TD-028 already has v12 files for the UI bundle). Test that it decodes and runs 30 days with no integrity violations.
- **Test:** As above.
- **Confidence:** High (gap). The bug it would catch is hypothetical.

---

### Checked and fine (no finding)
- Atomic save protocol, stray tmp handling, future-format refusal, checksum, migration contiguity, and per-step migration tests (v11, v12, v13, v16 each have a strip test). The v16 → v17 `openedAt` recovery round-trips (my probe). UInt64 RNG streams survive the JSONSerialization migration path (Linux probe; covered by the existing v9/v10 tests on CI).
- Command queue and pause/save flush (audit 2026-10-18 §2.4): fixed. `submit` → `applyNow`, so `restore`'s `pendingCommands.isEmpty` precondition cannot trip.
- Offline catch-up: rate, cap, untrusted clocks, solvency undo and deadline blocker. `deliveredEventCount` stays consistent across `restore`.
- `pump` precondition: the app feeds `ContinuousClock` deltas, which are never negative or non-finite.
- HubSnapshot: `words[0].first!` is safe (empty words are filtered out). `Dictionary(uniqueKeysWithValues:)` keys are unique per aircraft. Divisions are guarded. The background-traffic shuffle handles empty `free`.
- Late-game save size: a 5-year `ae-rival-probe` world is 0.68 MB, well under the 32 MB import limit.

## Files touched by proposed fixes
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveEnvelope.swift` (CORE-02, CORE-11)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Persistence/SaveStore.swift` (CORE-03, CORE-05, CORE-06, CORE-07 `touchMeta`, CORE-09 `validate`, CORE-14, CORE-15)
- `AirlineEmpireCore/Sources/AirlineEmpireCore/Session/GameSession.swift` (CORE-01)
- `AirlineEmpireApp/Sources/App/GameController.swift` (CORE-01, CORE-04, CORE-07, CORE-09, CORE-10 sorting, CORE-12, CORE-13)
- `AirlineEmpireApp/Sources/Screens/OperationsView.swift` (CORE-01 banner/caption, CORE-08)
- `AirlineEmpireApp/Sources/Screens/NewGameView.swift` (CORE-04 loading state, CORE-10)
- Tests: `AirlineEmpireCore/Tests/AirlineEmpireCoreTests/SaveStoreTests.swift`, `PersistenceTests.swift`, `LiveryMigrationTests.swift` (+ new `Fixtures/` dir), `AirlineEmpireApp/Tests` (controller save/load tests)
