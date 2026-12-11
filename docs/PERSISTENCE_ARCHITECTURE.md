# Airline Empire — Persistence Architecture

> Phase 1 document; Phase 13 implements the full system, but the format,
> versioning, and safety rules bind from the first serialized byte (Phase 3).

## 1. What is saved

Exactly one thing: the `GameState` value, wrapped in an envelope. Because all
authoritative data lives in `GameState` (ARCHITECTURE.md §3) there is no
"partial save" problem, no cross-store consistency problem, and no save
teardown ordering problem.

```
SaveEnvelope {
  magic: "AESAVE"
  formatVersion: Int          // starts at 1, bumps on ANY shape change
  contentVersion: String      // ContentCatalog version the save was written against
  appVersion: String          // informational
  savedAtTick: SimTime
  checksum: UInt64            // FNV-1a of payload bytes
  payload: <encoded GameState>
}
```

- Encoding: JSON via `Codable` initially (debuggable, diffable); the codec is
  behind a `SaveCodec` protocol so a binary codec can replace it later purely
  as an optimization (measured in Phase 20, not assumed).
- **[RULE]** `formatVersion` bumps whenever `GameState`'s encoded shape
  changes, with a migration (or an explicit documented refusal for
  pre-release versions — allowed only until the first public TestFlight).
- **[RULE]** RNG substream states, ID allocator counters, and the command
  batch boundary are part of the save — a restored game continues
  *identically* to an uninterrupted one (tested, SIMULATION_ARCHITECTURE §6).

## 2. Storage layout

```
Application Support/AirlineEmpire/
  saves/
    slot-<n>/
      current.aesave          // latest good save
      backup-1.aesave         // previous good save (rolled)
      backup-2.aesave
      daily.aesave            // restore point refreshed at most once per real day
      quarantine-*.aesave     // generations a recovery set aside (newest 3 kept, never loaded)
      meta.json               // slot metadata for the load screen + catch-up anchor (`savedAt`)
  autosave/  (same shape)
  analytics/ (bounded local metrics; loss-tolerable)
  settings.json               // app settings, not game state
```

## 3. Write protocol (crash-safe) **[RULE]**

1. Encode snapshot (off the simulation actor's hot path — snapshot is a
   value; encoding cannot race the simulation).
2. Write to `current.aesave.tmp` in the same directory.
3. `fsync` file, rename over rotation: `backup-1 → backup-2`,
   `current → backup-1`, `tmp → current` (rename is atomic on APFS/ext4).
4. Refresh `daily.aesave` (same tmp → fsync → rename) if it is missing or a
   real day old. The rolled backups are seconds apart at 16x; this one is not.
5. Update `meta.json` last, atomically. It is derivable, but its `savedAt`
   anchors offline catch-up, so a failed write removes the stale meta rather
   than leaving the previous save's. A save skipped because nothing changed
   still moves `savedAt` (`FileSaveStore.touchMeta`).
6. `fsync` the slot directory, so the renames themselves are durable.

Before any of this, `SaveManager.validate` refuses a state the loader would
refuse (integrity violation, unknown content), so a bad state never rotates
good generations out. Export runs the same check.

A kill at any step leaves at least one intact prior save. Repeated saves are
bounded I/O (no append-forever files).

## 4. When saves happen

- **Autosave:** on app backgrounding (scene phase), and every N game-days of
  fast-forward (N from Tuning). Autosave never blocks the UI thread and never
  tears state (value snapshot).
- **Manual slots:** explicit player saves; same protocol.
- **[RULE]** Any destructive UI action (new game over a slot) confirms and
  the old slot's backups survive until overwritten by new *successful* saves.

## 5. Load protocol

1. Read `current.aesave`; verify magic + checksum; decode envelope.
2. If damaged → try `backup-1`, then `backup-2`, then `daily`; report
   honestly to the player which generation loaded ("Restored from backup —
   you may have lost ~X of play"). A win past broken generations moves them
   to `quarantine-*` and the good ones up, so the next save never rotates a
   broken file over a good backup. A newer format, or content this build
   does not have, refuses the slot outright instead of falling back (an older
   backup would be loaded and then overwrite the newer save).
3. If `formatVersion < current` → run migration chain vN→vN+1→… Each
   migration is a pure function over the *decoded generic form* (JSON tree),
   registered in one table, individually unit-tested against a fixture save
   captured at that version. **[RULE]** Fixture saves are committed to the
   repo per released format version.
4. If `contentVersion` differs → content reconciliation: unknown content IDs
   in the save fail loudly (a removed aircraft type is a design bug —
   content is append-only once shipped, **[RULE]**); new content is simply
   available.
5. Validate integrity (`GameState.validateIntegrity()`), then hand to
   `GameSession`.

## 6. Failure honesty

The player is never shown "everything is fine" over a recovered/backup load,
and never loses more than the backup window silently. Corruption events are
recorded in local analytics for Phase 19/22 review.

A failing save is said while it matters: the session publishes `SaveHealth`
after every attempt, and the game shows a non-modal banner after two
failures in a row (or one no retry can fix), with retry and export where
they can help. Player-facing errors are sentences (`SaveError.errorDescription`,
`SaveFailure`); decoder detail goes to the device log only.

## 7. Explicit non-goals

No iCloud sync at v1 (offline-first; sync is a Phase 24 candidate with real
conflict design, not a checkbox). No backend. No encryption (saves are the
player's own data; obfuscation adds support cost, not value).

---

## 8. As-built (Phase 13)

- **`FileSaveStore`**: per-slot directories (`slot-<name>/`) with
  `current.aesave` + two rolled backups + cosmetic `meta.json`. Write
  protocol exactly as §3: tmp write → fsync → rotate via POSIX `rename`
  (atomic on APFS/ext4) → promote → meta last. Stray tmp files from
  crashed writes are harmless (tested).
- **`SaveManager`**: encode/save with derived `SlotMeta` (airline, game
  date, net worth, tick, era — no wall clock anywhere); load walks
  current → backup-1 → backup-2 and reports the loaded `generation` so the
  UI can be honest about recovery (§6). All-corrupt slots fail loudly.
- **Migrations**: `MigrationChain` of `SaveMigration` steps over the
  decoded JSON tree, wired into `JSONSaveCodec.decode`; contiguity
  determines `minimumSupportedVersion` automatically; future versions
  (newer app) refuse. Shipping chain at the time of writing: **v9→v10**
  (adds the fresh progression slice); the addendum below extends it to
  **v9→v10→v11**. Each is a real migration with a fixture-based test that
  migrates, verifies, and *runs* the migrated world. Formats below v9 are
  pre-release and refuse honestly. Fixture note: v9 fixtures are
  synthesized in-test (no public release shipped v9 bytes); from the first
  TestFlight on, committed binary fixtures accompany each released version.
- **Autosave**: `GameSession.attachSaveManager` + `saveNow(slot:)`;
  autosaves fire during `advance` every N game-days (default 7), never
  crash gameplay on IO errors (`lastSaveError` surfaces them), and lag at
  most one window (tested). Scene-phase saving is the app shell calling
  `saveNow` on backgrounding (Phase 14).
- 9 new tests (186 total): on-disk round trip + meta, backup rotation,
  corrupted-current → backup recovery → all-corrupt failure, stray tmp,
  10× disk save/load cycling equality, v9 migration lifecycle, pre-chain
  refusal, chain contiguity, session autosave + manual save equality.


---

## Addendum — v11 (2026-08-29)

`Airline.livery` (docs/GAME_DESIGN.md §4.1) took the format to **v11**, with
`MigrationV10AddLivery` in the shipping chain.

This is the first migration here that runs on data the project did not
create. v10 is the format TestFlight build 1.0.0 wrote to a real phone, so
"the chain is tested" stopped being a hygiene statement and started being
somebody's saved game. What the tests assert, in `LiveryMigrationTests`:

- a v10 save decodes with **every airline, balance, route and aircraft
  intact**, and the clock where it was left;
- the **player keeps the default livery** — it is the colour their whole game
  has been painted in, and a bug-fix build repainting it would be a strange
  thing to do to someone;
- **rivals get distinct liveries, deterministically**, assigned over
  `airlines.keys.sorted()` rather than dictionary order, so reopening the same
  save does not reshuffle the world's colours;
- the step is **idempotent**, and a payload with no airlines passes through
  rather than trapping;
- a 120-day run is **bit-identical** whichever livery it was played in, which
  is what makes this identity rather than a balance change wearing a hat.

The general rule this reinforces (§5): a migration's job is not to produce a
decodable tree. It is to hand the player back the game they left.

## Addendum — v12 (2026-09-01)

`WorldState.marketMoves` (AE-037) took the format to **v12**: a bounded
record (64 entries) of every airline's entry into and exit from a city
pair, written by `OpenRouteCommand`, `CloseRouteCommand` and the collapse
path. `MigrationV11AddMarketMoves` inserts an empty record — an older
world's current routes are intact, so its competitive picture is whole and
only the history of how it came to be is missing, which a v11 world never
had. Round-trip and migration are pinned by
`CompetitionTests.marketMovesPersistAndMigrate`; the v10→v11 fixture test
asserted `currentVersion == 12` at that revision and a chain reaching back to v9.

## Addendum: v13 (2026-09-08)

One-time rescue financing persists `Airline.rescueDecision` as `unreviewed`,
`accepted` or `declined`. The v12 migration defaults missing decisions to
`unreviewed` without replacing existing values or changing loans and cash.
The contiguous migration chain still reads v9 saves.

Optional flight and passenger contracts use the existing mission slice, with
new `MissionKind` cases. Their lifetime-counter baseline, deadline and reward
persist in the mission. `contract.lastAcceptedMonth` in event cooldowns records
the calendar month of acceptance, preventing repeated claims after completion
or reload. Existing v12 clients refuse the newer envelope instead of attempting
to decode unknown mission kinds.

## Addendum: v18 (2026-12-07)

Hub Phase D + E (docs/HUB_PROGRESSION_PLAN.md §5, decision D-018) take the
format to **v18**: the dedicated pier and the transfer centre in
`AirportFacilities`, the Hub status, each airline's connecting flows for the
day and monthly transfers per hub, each route's `connectionsToday`, a
flight's connecting passengers and fare, and the connecting share of a
route's month. Every field is optional, so `MigrationV17AddHubConnections`
only moves the version; the bump exists so a v17 build refuses a save that
may hold a pier, a transfer centre or the Hub status instead of dropping
them. The 6 Dec audit fields (`Route.fareToday`, `RouteMonthEconomics`
`serviceCents`/`seatsFlown`) were added inside v17 as optional keys.
`RealOlderSaveTests.realV17SaveLoadsAndRuns` opens a save the v17 engine
wrote (`AirlineEmpireApp/UITests/Fixtures/v17-before-hub-connections.json`),
flies it a month and re-saves it as v18. A v18 save cannot be opened by
1.2.x builds, which is why D + E ship in a release of their own.
