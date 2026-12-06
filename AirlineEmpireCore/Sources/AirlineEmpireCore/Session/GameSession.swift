/// The single façade the app talks to (docs/UI_ARCHITECTURE.md §1): owns the
/// engine on one actor, converts real elapsed time into ticks by speed, and
/// publishes snapshots and events.
///
/// Real-time pumping is driven from outside (`pump(elapsedSeconds:)`) so the
/// session contains no timers itself — the app shell attaches a display-link
/// or scheduled task, tests call `pump` with exact values. This keeps every
/// speed/pause behavior deterministic and testable (banned-API rules,
/// docs/TECHNICAL_STANDARDS.md §3).
public actor GameSession {
    public private(set) var speed: SimSpeed
    private let engine: SimulationEngine
    /// Fractional tick accumulator: real seconds already consumed but not
    /// yet amounting to a whole tick at the current speed.
    ///
    /// Readable because it is the missing half of the clock the presentation
    /// layer needs. `clock.now` steps in whole ticks; real time does not, so
    /// a renderer that predicts between ticks from the tick alone is
    /// predicting from a value that is up to one tick stale — and the error
    /// is not constant, so it corrects *backwards* every time a tick lands
    /// (tasks/BUGS.md BUG-058). `clock.now + pendingGameMinutes` is the
    /// continuous game time the pump has actually been handed, and it only
    /// ever moves forwards. Read-only: the simulation still advances in
    /// whole ticks and nothing outside may nudge the accumulator.
    public private(set) var pendingGameMinutes: Double = 0

    private var saveManager: SaveManager?
    private var autosaveSlot = "auto"
    private var autosaveEveryGameDays: Int64 = 7
    private var lastAutosaveDay: Int64 = 0
    /// Most recent autosave failure, if any, as the player-facing message.
    public private(set) var lastSaveError: String?
    /// Whether saves are landing, after every attempt. Published through
    /// `saveHealthUpdates()`: a failing autosave used to set only
    /// `lastSaveError`, which nothing read, so a player could play on for
    /// hours on a game that had stopped saving (CORE-01).
    public private(set) var saveHealth: SaveHealth = .healthy
    private var saveHealthContinuations: [Int: AsyncStream<SaveHealth>.Continuation] = [:]

    private var snapshotContinuations: [Int: AsyncStream<GameState>.Continuation] = [:]
    /// Event subscriptions; `playerFeedOnly` subscribers receive only events
    /// the player's airline may see (see EventFeed.swift / BUG-004).
    private var eventContinuations: [Int: (continuation: AsyncStream<SimEvent>.Continuation,
                                           playerFeedOnly: Bool)] = [:]
    private var rejectionContinuations: [Int: AsyncStream<CommandRejection>.Continuation] = [:]
    private var nextSubscriptionID = 0
    private var deliveredEventCount: Int64

    public init(state: GameState, systems: [any SimulationSystem],
                catalog: ContentCatalog = .empty, speed: SimSpeed = .paused) {
        self.engine = SimulationEngine(state: state, systems: systems, catalog: catalog)
        self.speed = speed
        self.deliveredEventCount = state.eventLog.totalCount
    }

    // MARK: State access

    public var snapshot: GameState { engine.state }

    /// Limits new expansion while existing aircraft, routes and time keep running.
    public func setProgressionCeiling(_ ceiling: Era) {
        engine.progressionCeiling = ceiling
    }

    public func snapshots() -> AsyncStream<GameState> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            nextSubscriptionID += 1
            let id = nextSubscriptionID
            snapshotContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSnapshotContinuation(id) }
            }
            continuation.yield(engine.state)
        }
    }

    /// Simulation events as they happen. `playerFeedOnly` restricts delivery
    /// to what the player's airline may see — its own business, world news,
    /// and rivals' public fates — instead of every airline's private
    /// bookkeeping (see EventFeed.swift).
    public func events(playerFeedOnly: Bool = false) -> AsyncStream<SimEvent> {
        AsyncStream { continuation in
            nextSubscriptionID += 1
            let id = nextSubscriptionID
            eventContinuations[id] = (continuation, playerFeedOnly)
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeEventContinuation(id) }
            }
        }
    }

    /// Rejections of commands the engine validated at a tick boundary.
    ///
    /// `submit` used to queue a command while the simulation was running and
    /// this stream was the only way its refusal reached the player (BUG-005).
    /// `submit` now applies every command immediately and returns its result,
    /// so nothing the session submits arrives here any more; the stream stays
    /// for subscribers that still listen, and for any command an engine-level
    /// caller enqueues.
    public func rejections() -> AsyncStream<CommandRejection> {
        AsyncStream { continuation in
            nextSubscriptionID += 1
            let id = nextSubscriptionID
            rejectionContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeRejectionContinuation(id) }
            }
        }
    }

    /// Save health after every save attempt, starting with the current
    /// value. Newest-only: a consumer wants where things stand, not the
    /// history of how they got there.
    public func saveHealthUpdates() -> AsyncStream<SaveHealth> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            nextSubscriptionID += 1
            let id = nextSubscriptionID
            saveHealthContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSaveHealthContinuation(id) }
            }
            continuation.yield(saveHealth)
        }
    }

    /// Founds the standard competitor cast around the player's world
    /// (new-game bootstrap; no-op without a player airline).
    public func populateStandardWorld(competitors: Int,
                                      competitorCash: Money = Money.dollars(120_000_000)) {
        guard let player = engine.state.airlines.values.first(where: { $0.kind == .player })
        else { return }
        WorldSetup.createCompetitors(engine: engine, count: competitors,
                                     playerHome: player.homeAirport,
                                     startingCash: competitorCash)
        publish()
    }

    /// Complete scenario-driven new-game setup: founds the player airline
    /// with the scenario's capital and populates the competitor cast.
    /// Returns the founding result so the UI can surface a rejection.
    @discardableResult
    public func beginScenario(_ spec: ScenarioSpec, airlineName: String,
                              home: AirportCode,
                              livery: Livery = .default) -> CommandResult {
        let result = engine.applyNow(FoundAirlineCommand(
            airlineName: airlineName, kind: .player, homeAirport: home,
            startingCash: spec.playerStartingCash, livery: livery))
        if result == .applied {
            populateStandardWorld(competitors: spec.competitorCount,
                                  competitorCash: spec.competitorStartingCash)
        }
        publish()
        return result
    }

    // MARK: Persistence

    /// Attaches persistence: explicit saves plus periodic autosaves during
    /// fast-forward (docs/PERSISTENCE_ARCHITECTURE.md §4).
    public func attachSaveManager(_ manager: SaveManager, autosaveSlot: String = "auto",
                                  autosaveEveryGameDays: Int64 = 7) {
        self.saveManager = manager
        self.autosaveSlot = autosaveSlot
        self.autosaveEveryGameDays = max(1, autosaveEveryGameDays)
        self.lastAutosaveDay = engine.state.clock.now.dayIndex
    }

    /// Stops all saving from this session. For a slot the app is about to
    /// delete: an autosave already running finishes first (the actor runs
    /// one call at a time), and none starts after.
    public func detachSaveManager() {
        saveManager = nil
    }

    /// Saves the current snapshot to a slot (also used on backgrounding).
    public func saveNow(slot: String) throws {
        guard let saveManager else { throw SaveError.corruptPayload("No save manager attached") }
        do {
            try saveManager.save(engine.state, slot: slot)
            recordSave(nil, attempt: .explicit)
        } catch {
            // Recorded as well as thrown: the caller reports this one, but a
            // run of failures is one story whichever save hit it.
            recordSave(error, attempt: .explicit)
            throw error
        }
    }

    private func autosaveIfDue() {
        guard let saveManager else { return }
        let day = engine.state.clock.now.dayIndex
        guard day - lastAutosaveDay >= autosaveEveryGameDays else { return }
        do {
            try saveManager.save(engine.state, slot: autosaveSlot)
            lastAutosaveDay = day
            recordSave(nil, attempt: .autosave)
        } catch {
            // Never crash gameplay over IO; publish and retry next window.
            // The refusal itself stays: it is what protects the generations
            // already on disk.
            lastAutosaveDay = day
            recordSave(error, attempt: .autosave)
        }
    }

    private func recordSave(_ error: (any Error)?, attempt: SaveHealth.Attempt) {
        let health = saveHealth.recording(error, attempt: attempt)
        if attempt == .autosave { lastSaveError = health.lastFailure?.message }
        // A success after a success changes nothing worth publishing; every
        // failure is, since the count moved.
        guard health != saveHealth else { return }
        saveHealth = health
        for continuation in saveHealthContinuations.values {
            continuation.yield(health)
        }
    }

    // MARK: Control

    /// Changes speed. The fractional tick survives it.
    ///
    /// Pausing used to drop the fraction, so that resume behaviour did not
    /// depend on when the pause happened. That independence was worth very
    /// little — the fraction is wall-clock change nobody can observe in the
    /// simulation — and it cost the one thing that is observable: the
    /// continuous clock `clock.now + pendingGameMinutes` jumped backwards by
    /// up to a whole tick at the instant of the pause, and the map moved
    /// every aircraft back with it (tasks/BUGS.md BUG-058). Keeping the
    /// fraction makes the pause button do exactly what it says — stop the
    /// world where it is — and resume continue from there.
    public func setSpeed(_ newSpeed: SimSpeed) {
        speed = newSpeed
    }

    /// Converts elapsed real time into ticks at the current speed and
    /// advances the engine. Returns the number of ticks run.
    @discardableResult
    public func pump(elapsedSeconds: Double) -> Int {
        precondition(elapsedSeconds >= 0 && elapsedSeconds.isFinite)
        guard speed != .paused else { return 0 }
        pendingGameMinutes += elapsedSeconds * speed.gameMinutesPerRealSecond
        let tickMinutes = Double(engine.state.meta.tickMinutes)
        let ticks = Int(pendingGameMinutes / tickMinutes)
        guard ticks > 0 else { return 0 }
        pendingGameMinutes -= Double(ticks) * tickMinutes
        advance(ticks: ticks)
        return ticks
    }

    /// Advances exactly `ticks` ticks regardless of speed (used by
    /// "advance to next morning" and by tests).
    public func advance(ticks: Int) {
        // Chunked so autosave and snapshots keep pace with long
        // fast-forwards (docs/SIMULATION_ARCHITECTURE.md §3).
        var remaining = ticks
        let chunk = Int(GameCalendar.minutesPerDay / engine.state.meta.tickMinutes)
        while remaining > 0 {
            let step = min(chunk, remaining)
            // Events stream out tick by tick, not once per chunk. A chunk is a
            // whole game day, and a busy world posts more events in a day than
            // the bounded log holds: publishing only at the end of the chunk
            // delivered the last 512 and silently dropped the rest — the
            // player's own business included, pushed out by rival traffic
            // (TD-032). The engine is chunk-invariant, so one tick at a time
            // lands on exactly the same world.
            for _ in 0..<step {
                engine.advance(ticks: 1)
                // The engine's results are overwritten by the next advance,
                // so rejections must be published now.
                publishRejections()
                publishEvents()
            }
            remaining -= step
            autosaveIfDue()
            publish()
        }
    }

    /// Runs the simulation to the start of the next game day's operations —
    /// `OpsTuning.operatingDayStartMinute`, 06:00 — rather than to midnight.
    ///
    /// It used to stop at 00:00 (BUG-061): the one instant in twenty-four
    /// hours when nothing flies, under a control whose name, icon and
    /// VoiceOver label all promise a morning. Always the *next* day's
    /// morning, even when pressed before dawn, so every press moves the date
    /// by exactly one — the UI journeys count days by it.
    public func advanceToNextMorning() {
        let now = engine.state.clock.now
        let dayStart = min(max(0, engine.catalog.tuning.ops.operatingDayStartMinute),
                           GameCalendar.minutesPerDay - 1)
        let nextMorning = (now.dayIndex + 1) * GameCalendar.minutesPerDay + dayStart
        let minutes = nextMorning - now.rawMinutes
        advance(ticks: Int(minutes / engine.state.meta.tickMinutes))
    }

    /// Advances the world for time the player spent away, capped and
    /// protected (`OfflineCatchUp.swift`), and returns the account of it — or
    /// nil when the absence earned nothing or there is no airline to run.
    ///
    /// The ticks are the ordinary ones, run singly as `advance` runs them, so
    /// events stream and autosaves land exactly as in play. Two things are
    /// different. Before each tick the session asks whether the world must
    /// wait for the player (`OfflineCatchUp.blocker`). And a tick that
    /// crosses a day boundary — the only kind that runs the solvency watch —
    /// is run against a held copy of the world: if it started the
    /// administration countdown, restructured the airline or ended the game,
    /// the copy is put back and the catch-up stops there. The undone tick's
    /// events were never published, so nothing outside ever saw it.
    ///
    /// Deterministic: the same world and the same absence produce the same
    /// world and the same report, and a catch-up that nothing stopped equals
    /// `advance(ticks:)` over the same ticks.
    public func catchUp(awaySeconds: Double) -> OfflineCatchUpReport? {
        let tuning = engine.catalog.tuning.offline
        let tickMinutes = engine.state.meta.tickMinutes
        let planned = OfflineCatchUp.plannedTicks(awaySeconds: awaySeconds,
                                                  tickMinutes: tickMinutes, tuning: tuning)
        guard planned > 0, var tally = OfflineCatchUpTally(state: engine.state) else { return nil }
        let tick = SimDuration(minutes: tickMinutes)
        let chunk = Int(GameCalendar.minutesPerDay / tickMinutes)
        var ran = 0
        var stop: OfflineCatchUpReport.StopReason?
        while ran < planned {
            let now = engine.state.clock.now
            let next = now + tick
            if let reason = OfflineCatchUp.blocker(in: engine.state, nextTick: next,
                                                   catalog: engine.catalog) {
                stop = reason
                break
            }
            let mark = tally.mark(engine.state)
            // Held only across a day boundary: holding the world across every
            // tick would make each one copy every container it touches.
            let undo: GameState? = next.dayIndex != now.dayIndex ? engine.state : nil
            engine.advance(ticks: 1)
            if let undo, let reason = OfflineCatchUp.violation(before: undo, after: engine.state) {
                engine.restore(undo)
                stop = reason
                break
            }
            tally.record(from: mark, to: engine.state)
            publishRejections()
            publishEvents()
            ran += 1
            if ran % chunk == 0 {
                autosaveIfDue()
                publish()
            }
        }
        autosaveIfDue()
        publish()
        return tally.report(state: engine.state, awaySeconds: awaySeconds, tuning: tuning,
                            ticksRun: ran, stopReason: stop)
    }

    /// Submits a command and applies it at once, paused or running.
    ///
    /// A running game used to queue the command until the next tick
    /// boundary — up to 3.75 real seconds at 1x — and report nothing. The
    /// screen went on showing the world without the purchase, so a second
    /// tap bought a second aircraft; and pausing or backgrounding never
    /// drained the queue, so a save taken in that window lost the command
    /// outright (audit 2026-10-18 §2.4). The session is an actor and never
    /// runs a command in the middle of a tick, so "now" is already a defined
    /// point between two ticks — the same one a paused game has always used
    /// — and the caller gets the definitive result.
    @discardableResult
    public func submit(_ command: any Command) -> CommandResult {
        let result = engine.applyNow(command)
        publish()
        return result
    }

    // MARK: Publishing

    private func publish() {
        let state = engine.state
        for continuation in snapshotContinuations.values {
            continuation.yield(state)
        }
        publishEvents()
    }

    /// Streams events not yet delivered. The log is bounded, so a consumer
    /// that falls a full ring behind misses old events by design — which is
    /// why `advance` calls this every tick rather than once per chunk.
    private func publishEvents() {
        let state = engine.state
        let missed = state.eventLog.totalCount - deliveredEventCount
        guard missed > 0 else { return }
        deliveredEventCount = state.eventLog.totalCount
        guard !eventContinuations.isEmpty else { return }
        let available = min(Int(missed), state.eventLog.recent.count)
        let player = state.playerAirline?.id
        for event in state.eventLog.recent.suffix(available) {
            // Classified against the state that produced the event, so
            // ownership is resolved before anything can be sold on.
            let playerVisible = player.map { state.isFeedEvent(event, for: $0) } ?? false
            for (continuation, playerFeedOnly) in eventContinuations.values
            where !playerFeedOnly || playerVisible {
                continuation.yield(event)
            }
        }
    }

    private func publishRejections() {
        guard !rejectionContinuations.isEmpty else { return }
        for result in engine.lastCommandResults {
            guard case .rejected(let rejection) = result else { continue }
            for continuation in rejectionContinuations.values {
                continuation.yield(rejection)
            }
        }
    }

    private func removeSnapshotContinuation(_ id: Int) {
        snapshotContinuations[id] = nil
    }

    private func removeEventContinuation(_ id: Int) {
        eventContinuations[id] = nil
    }

    private func removeRejectionContinuation(_ id: Int) {
        rejectionContinuations[id] = nil
    }

    private func removeSaveHealthContinuation(_ id: Int) {
        saveHealthContinuations[id] = nil
    }
}

/// Presentation-facing speeds (docs/CORE_LOOP.md §2): at 1× a game-day takes
/// six real minutes.
public enum SimSpeed: String, Codable, Sendable, CaseIterable {
    case paused
    case x1
    case x4
    case x16

    public var gameMinutesPerRealSecond: Double {
        switch self {
        case .paused: 0
        case .x1: 4      // 1440 game-min / 360 real-s
        case .x4: 16
        case .x16: 64
        }
    }
}
